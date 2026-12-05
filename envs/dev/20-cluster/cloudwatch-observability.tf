# 관측 애드온 amazon-cloudwatch-observability(Container Insights, #189, 설계 3.2 · 8.1)
#
# - 스위치 var.enable_cloudwatch_observability(기본 false). 꺼져 있으면 애드온 · 역할을 만들지 않는다 → 지금 동작은 그대로.
#   켜는 방법 · 하루 켜서 비용 보기는 #189(설계 8.1: 「수집 비용을 첫날 청구로 확인한 뒤 켤지 정한다」).
# - 하는 일: 노드마다 CloudWatch 에이전트(노드 · 파드 · 컨테이너 지표) + Fluent Bit(컨테이너 stdout/stderr → CloudWatch Logs).
# - 로그 그룹은 00-foundation(container-insights-logs.tf, 상시, 보존 7일)이 미리 만든다 — 이 스택에 두면 매일 DOWN 에 지워져
#   「DOWN 뒤에도 남는다」는 목적이 사라지고, 애드온에 맡기면 보존 무기한이 된다(#112 와 같은 이유).
# - 권한: 노드 역할이 아니라 에이전트 ServiceAccount(amazon-cloudwatch/cloudwatch-agent)에만 Pod Identity 로
#   범위를 좁힌 인라인 정책(아래 aws_iam_role_policy.cwo — 관리형 CloudWatchAgentServerPolicy 를 쓰지 않는 이유도 거기). 신뢰 정책은 ebs-csi.tf 와 같은 방식.
# - Application Signals 는 끈다: 켜져 있으면(기본값 true, v8.0.1 설정 스키마 2026-12-02 조회) 웹훅이 업무 파드에
#   계측용 init 컨테이너를 끼워 넣는다 — 레지스트리 정책(allowed-registries) · 읽기 전용 루트 · PSA 와 부딪히고 이 프로젝트에 필요 없다.
# - 정책 예외: amazon-cloudwatch 네임스페이스는 이미 security-tier 예외 목록에 있다(gitops/policies). PSA 라벨은 붙이지 않는다 —
#   수집기가 hostPath(노드 로그 · /proc)를 써서 restricted 를 통과하지 못한다(kube-system 과 같은 이유).
#   확인 필요(켜는 날): 애드온 이미지가 레지스트리 정책의 EKS 애드온 레지스트리(602401143452) 안에 있는지 — 아니면 파드가 거부된다.
# - 테인트(2026-12-03 정정): 최상위 tolerations 기본값([{key:"", operator:Exists}])은 수집기(DaemonSet)에 적용되지만,
#   operator(controller-manager Deployment)는 manager.tolerations(기본 [])를 따른다 — 시스템 노드(CriticalAddonsOnly)에 못 올라간다.
#   12-02 에 켰을 때는 Karpenter 앱 노드(테인트 없음)가 이미 있어 드러나지 않았고, 12-03 새 UP 에서는 20-cluster 단계에
#   시스템 노드뿐이라 애드온이 DEGRADED(「2 node(s) had untolerated taint(s)」) → 생성 20분 시간 초과로 UP 실패.
#   그래서 manager 에만 coredns · metrics-server 와 같은 toleration 을 준다(최상위 tolerations 는 기본값 그대로 — 덮어쓰지 않음).

locals {
  cwo_namespace       = "amazon-cloudwatch"
  cwo_service_account = "cloudwatch-agent"

  # main.tf 의 addons 에 합쳐진다. 꺼져 있으면 빈 맵.
  cwo_addon = var.enable_cloudwatch_observability ? {
    amazon-cloudwatch-observability = {
      addon_version = var.addon_versions["amazon-cloudwatch-observability"]
      # 실패한 생성을 교체할 때 막히지 않게(2026-12-03): 모듈 기본값은 preserve = true(지울 때 쿠버네티스 자원 · Pod Identity 연결을
      # 남김) · resolve_conflicts_on_create = NONE(남은 자원과 겹치면 중단)이라, 12-03 교체가 「Association already exists」(409) →
      # 「ConfigurationConflict」(인증서 Secret · 웹훅 caBundle)로 두 번 실패했다. 지울 때 함께 정리하고, 남은 것이 있으면 덮어쓴다.
      # 매일 DOWN 은 클러스터째 지우므로 이 값과 무관하다.
      preserve                    = false
      resolve_conflicts_on_create = "OVERWRITE"
      configuration_values = jsonencode({
        applicationSignals = { enabled = false }
        # operator 가 시스템 노드에 뜨게(위 「테인트」). 키는 v8.0.1 설정 스키마의 manager.tolerations(2026-12-03 조회).
        manager = { tolerations = [{ key = "CriticalAddonsOnly", operator = "Exists" }] }
      })
      pod_identity_association = [{
        role_arn        = aws_iam_role.cwo[0].arn
        service_account = local.cwo_service_account
      }]
    }
  } : {}
}

data "aws_iam_policy_document" "cwo_trust" {
  statement {
    sid     = "PodIdentity"
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/eks-cluster-name"
      values   = [var.cluster_name]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = [local.cwo_namespace]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = [local.cwo_service_account]
    }
  }
}

resource "aws_iam_role" "cwo" {
  count = var.enable_cloudwatch_observability ? 1 : 0

  name               = "${var.cluster_name}-cloudwatch-agent"
  description        = "CloudWatch agent / Fluent Bit (Pod Identity, amazon-cloudwatch/cloudwatch-agent only, #189)"
  assume_role_policy = data.aws_iam_policy_document.cwo_trust.json
}

# 권한(#189 짚을 점 1, 문진중 동의) — AWS 관리형 CloudWatchAgentServerPolicy 대신 범위를 좁힌 인라인 정책.
# - 관리형 정책은 logs:PutRetentionPolicy · PutLogEvents · CreateLogGroup 이 모든 로그 그룹(*)에 열려 있다.
#   수집기는 모든 노드(업무 스팟 노드 포함)에서 hostPath 로 도는 DaemonSet 이라, 노드가 뚫리면 이 역할로
#   EKS 감사 로그 · RDS 로그 등 다른 기록의 보관 기간을 줄이거나 가짜 줄을 끼워 넣을 수 있었다(설계 카드 1 · 2 의 「거부가 남는 곳」).
# - 남긴 것: 로그 쓰기는 00-foundation 이 만든 /aws/containerinsights/<클러스터>/* 4개 그룹만, 지표는 ContainerInsights 이름공간만,
#   EC2 볼륨 · 태그 읽기. 뺀 것: CreateLogGroup(Terraform 이 미리 만듦) · PutRetentionPolicy · X-Ray(Application Signals 끔) ·
#   SSM(설정은 애드온이 줌) · PutProfileRecords.
# - 확인 못 함(켜는 날, 수집기 로그의 AccessDenied 로 드러남): ① Fluent Bit 가 그룹이 있어도 CreateLogGroup 을 부르는지
#   ② 에이전트가 ContainerInsights 밖의 이름공간으로 PutMetricData 를 보내는지 ③ Fluent Bit 도 cloudwatch-agent SA 를 쓰는지.
#   거부가 나오면 그 동작을 위 4개 그룹 · 그 이름공간에만 더한다(* 로 넓히지 않음, #189 합의).
#
# Trivy AWS-0057(자원 *): DescribeLogGroups · PutMetricData · ec2:Describe* 는 자원을 지정할 수 없는 동작이다.
# PutMetricData 는 조건(cloudwatch:namespace)으로 좁혔고, 나머지는 읽기 전용이다.
data "aws_iam_policy_document" "cwo" {
  statement {
    sid = "WriteContainerInsightsLogsOnly"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    # 그룹 ARN 뒤의 * 가 :log-stream:<이름> 까지 덮는다.
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/containerinsights/${var.cluster_name}/*"]
  }

  statement {
    sid       = "DescribeLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }

  statement {
    sid       = "PutContainerInsightsMetricsOnly"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["ContainerInsights"]
    }
  }

  statement {
    sid = "ReadNodeVolumesAndTags"
    actions = [
      "ec2:DescribeVolumes",
      "ec2:DescribeTags",
    ]
    resources = ["*"]
  }
}

#trivy:ignore:AWS-0057
resource "aws_iam_role_policy" "cwo" {
  count = var.enable_cloudwatch_observability ? 1 : 0

  name   = "container-insights"
  role   = aws_iam_role.cwo[0].id
  policy = data.aws_iam_policy_document.cwo.json
}
