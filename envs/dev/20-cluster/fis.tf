# 스팟 중단 시험(#102 18.5) — AWS FIS 로 Karpenter 앱 노드(스팟) 1대에 「2분 뒤 회수」 알림을 실제로 보낸다.
#
# 왜 FIS 인가: Karpenter 의 중단 처리(karpenter.tf 의 SQS 대기열 + EventBridge 규칙)는 진짜 스팟 회수 알림이 와야만 돈다.
#   AWS 가 실제로 회수하기를 기다릴 수 없으므로, FIS 의 aws:ec2:send-spot-instance-interruptions 로 같은 알림
#   (EC2 Spot Instance Interruption Warning → EventBridge → SQS)을 만들어 끝에서 끝까지 확인한다.
# 왜 20-cluster 에 두나: 대상(앱 노드)이 이 스택과 같이 생기고 지워진다. 매일 지우는 스택이라 템플릿 · 역할 · 로그 그룹도
#   매일 같이 지워진다 → 템플릿 ID 는 켤 때마다 바뀐다(아래 output 으로 확인). 로그도 그날 지워지므로 시간 기록은 #102 에 남긴다.
# 비용: 템플릿 · 역할 · 빈 로그 그룹은 요금 없음. 실험을 돌릴 때만 FIS 작업-분 요금(약 0.10달러/작업-분 — 서울 단가 확인 필요,
#   이 실험은 1개 작업 · 약 2분)과 로그 수집 요금(몇 KB)이 든다. 회수된 노드의 대체 노드는 Karpenter 가 띄우는 평소 EC2 요금.
# 정지 조건: 없음(source = "none") — 대상이 1대뿐이고 작업이 한 번 알림을 보내고 끝나므로 멈출 지점이 없다.
#
# 시험 날 순서(요약 — 자세한 것은 PR 본문):
#   1) kubectl get nodes -L karpenter.sh/capacity-type,karpenter.sh/nodepool   # apps 노드 중 spot 이 1대 이상인지
#      (NodePool apps 는 on-demand · spot 둘 다 허용 → 그날 spot 이 없을 수 있다. 없으면 임시 파드에
#       nodeSelector karpenter.sh/capacity-type=spot 을 주어 spot 노드를 띄운다 — 확인 필요)
#   2) terraform output -raw fis_spot_interruption_template_id   (또는 aws fis list-experiment-templates)
#   3) aws fis start-experiment --experiment-template-id <id>
#   4) 다른 창: kubectl get nodes -w / kubectl -n kube-system logs deploy/karpenter -f | Select-String -Pattern interrupt
#   5) aws fis get-experiment --id <실험 ID> 로 대상 인스턴스 확인, 노드 taint · drain · 대체 노드 · 파드 재배치 시각을 #102 에 기록

locals {
  # 대상 고르기 · IAM 조건에 함께 쓰는 태그(2026-12-02 실제 Karpenter 노드 EC2 태그로 확인).
  # - karpenter.sh/nodepool = apps : 앱 노드(NodePool apps)만. 시스템 노드 그룹(관리형)에는 이 태그가 없다.
  # - kubernetes.io/cluster/<클러스터> = owned : 이 클러스터 노드만.
  # aws: 로 시작하는 태그(aws:eks:cluster-name 등)는 AWS 예약 태그라 조건 · 대상에 쓰지 않는다.
  fis_target_tags = {
    "karpenter.sh/nodepool"                     = "apps"
    "kubernetes.io/cluster/${var.cluster_name}" = "owned"
  }
}

# --- 실험 역할 --------------------------------------------------------------------------------

# FIS 서비스만, 이 계정의 실험에서만 맡는다(혼동된 대리인 방지).
data "aws_iam_policy_document" "fis_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["fis.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${data.aws_partition.current.partition}:fis:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:experiment/*"]
    }
  }
}

resource "aws_iam_role" "fis" {
  name               = "${var.cluster_name}-fis-spot-interruption"
  description        = "FIS spot interruption test (#102) - Karpenter apps spot nodes only"
  assume_role_policy = data.aws_iam_policy_document.fis_trust.json
}

data "aws_iam_policy_document" "fis" {
  # 중단 알림 — 이 클러스터 · NodePool apps 태그가 둘 다 붙은 스팟 인스턴스만.
  # SendSpotInstanceInterruptions 는 instance 자원에서 aws:ResourceTag/<키> · ec2:InstanceMarketType 을 지원한다
  # (서비스 권한 참조 ec2.json, 2026-12-02 조회).
  statement {
    sid       = "InterruptKarpenterAppSpotNodes"
    actions   = ["ec2:SendSpotInstanceInterruptions"]
    resources = ["arn:${data.aws_partition.current.partition}:ec2:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:instance/*"]

    dynamic "condition" {
      for_each = local.fis_target_tags
      content {
        test     = "StringEquals"
        variable = "aws:ResourceTag/${condition.key}"
        values   = [condition.value]
      }
    }
    condition {
      test     = "StringEquals"
      variable = "ec2:InstanceMarketType"
      values   = ["spot"]
    }
  }

  # 대상 찾기(태그 · State.Name 필터) — DescribeInstances 는 자원 · 태그 조건을 지원하지 않아 "*" 뿐이다(조회만).
  statement {
    sid       = "ResolveTargets"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }

  # 실험 로그를 CloudWatch Logs 로 보내는 설정(vended logs V1 권한). 이 네 작업은 자원 수준 권한이 없어 "*".
  # PutResourcePolicy 는 로그 그룹 자원 정책(delivery.logs.amazonaws.com 쓰기 허용)을 넣는 데 쓰인다.
  statement {
    sid = "ExperimentLogDelivery"
    actions = [
      "logs:CreateLogDelivery",
      "logs:PutResourcePolicy",
      "logs:DescribeResourcePolicies",
      "logs:DescribeLogGroups",
    ]
    resources = ["*"]
  }
}

# Trivy 예외: AWS-0057(와일드카드 자원) — DescribeInstances 와 로그 전달 작업은 자원 수준 권한이 없다.
# 변경 작업(SendSpotInstanceInterruptions)은 instance ARN + 태그 · 스팟 조건으로 좁혔다.
#trivy:ignore:AWS-0057
resource "aws_iam_role_policy" "fis" {
  name   = "spot-interruption"
  role   = aws_iam_role.fis.id
  policy = data.aws_iam_policy_document.fis.json
}

# --- 실험 로그 --------------------------------------------------------------------------------

# AWS-0017(고객 관리 키 아님): 다른 로그 그룹과 같은 이유 — 키 요금 · 권한이 늘고, 시험용이며 스택과 함께 매일 지워진다.
#trivy:ignore:AWS-0017
resource "aws_cloudwatch_log_group" "fis" {
  name              = "/aws/fis/${var.cluster_name}-spot-interruption"
  retention_in_days = 7
}

# --- 실험 템플릿 ------------------------------------------------------------------------------

resource "aws_fis_experiment_template" "spot_interruption" {
  description = "Karpenter apps spot node 1 - interruption notice 2 min before (#102 18.5)"
  role_arn    = aws_iam_role.fis.arn

  # 대상: 실행 중인 스팟 인스턴스 중 태그가 맞는 것 1대(무작위).
  target {
    name           = "KarpenterAppSpotNode"
    resource_type  = "aws:ec2:spot-instance"
    selection_mode = "COUNT(1)"

    dynamic "resource_tag" {
      for_each = local.fis_target_tags
      content {
        key   = resource_tag.key
        value = resource_tag.value
      }
    }

    filter {
      path   = "State.Name"
      values = ["running"]
    }
  }

  # 실제 회수와 같은 2분 예고. 2분 뒤 인스턴스는 실제로 종료된다(NodePool 이 대체 노드를 띄운다).
  action {
    name      = "send-spot-interruption"
    action_id = "aws:ec2:send-spot-instance-interruptions"

    parameter {
      key   = "durationBeforeInterruption"
      value = "PT2M"
    }

    target {
      key   = "SpotInstances"
      value = "KarpenterAppSpotNode"
    }
  }

  stop_condition {
    source = "none"
  }

  log_configuration {
    log_schema_version = 2

    cloudwatch_logs_configuration {
      log_group_arn = "${aws_cloudwatch_log_group.fis.arn}:*"
    }
  }

  tags = {
    Name = "${var.cluster_name}-spot-interruption"
  }

  # 역할에 권한이 붙은 뒤에 템플릿을 만든다(템플릿 생성 때 역할 · 로그 대상을 검증).
  depends_on = [aws_iam_role_policy.fis]
}

output "fis_spot_interruption_template_id" {
  description = "스팟 중단 시험 FIS 템플릿 ID(#102) — 스택을 켤 때마다 바뀐다"
  value       = aws_fis_experiment_template.spot_interruption.id
}
