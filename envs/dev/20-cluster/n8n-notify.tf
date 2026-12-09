# n8n → Slack 알림(#257) — n8n 이 SNS aws-lab-alerts 에 발행하면 기존 경보 요약 Lambda 가 Slack ops 로 보낸다.
#
# 역할 두 개(n8n 2.49.9 의 「AWS (Assume Role)」 자격 증명 · Use System Credentials 가 이 순서로 쓴다 — 소스 확인):
#   n8n 파드 ─Pod Identity→ aws-lab-dev-n8n(pod-identity.tf) ─sts:AssumeRole→ aws-lab-dev-n8n-notify ─sns:Publish→ aws-lab-alerts
# - aws-lab-dev-n8n: 아래 알림 역할로 바꾸는 것만 할 수 있다. 다른 AWS 권한 없음.
# - aws-lab-dev-n8n-notify: aws-lab-alerts 주제 하나에 발행만. 신뢰는 위 역할 하나.
# - 설계 예외: 업무 앱 파드에는 역할을 주지 않는다(설계 4.2)의 첫 예외. 권한이 주제 하나 발행뿐이고, n8n 편집기는 Cognito 뒤 2명만 쓴다.
#   n8n 에서 이 자격 증명은 어떤 워크플로든 쓸 수 있으므로 「편집기를 쓰는 사람 = 이 주제에 발행할 수 있는 사람」이다.
# - 주제 정책(00-foundation alerts.tf AccountOwner)이 같은 계정 주체의 발행을 이미 허용하므로 주제 쪽은 바꾸지 않는다.
# - 네트워크: SNS · STS 는 10-network 의 VPC 엔드포인트(사설 DNS)로 간다 — n8n 에 인터넷을 열지 않는다.
# - sts:TagSession: Pod Identity 가 붙이는 세션 태그는 모두 transitive 라 역할 체이닝 때 따라간다. 대상 역할의 신뢰 정책에
#   sts:TagSession 이 없으면 AssumeRole 이 실패한다(EKS 「pod-id-abac」 · 「pod-id-assign-target-role」 문서) — 양쪽에 넣는다.

locals {
  n8n_notify_role_name = "${var.cluster_name}-n8n-notify"
  alerts_topic_arn     = "arn:${local.partition}:sns:${local.region}:${local.account_id}:aws-lab-alerts"
}

# n8n 파드 역할의 권한 — 알림 역할로 바꾸기만(ARN 은 이름으로 만든다: 알림 역할의 신뢰가 이 역할을 참조하므로 순환을 피한다).
data "aws_iam_policy_document" "n8n" {
  statement {
    sid       = "AssumeNotifyRoleOnly"
    effect    = "Allow"
    actions   = ["sts:AssumeRole", "sts:TagSession"]
    resources = ["arn:${local.partition}:iam::${local.account_id}:role/${local.n8n_notify_role_name}"]
  }
}

data "aws_iam_policy_document" "n8n_notify_trust" {
  statement {
    sid     = "FromN8nPodRoleOnly"
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.workload["n8n"].arn]
    }
  }
}

data "aws_iam_policy_document" "n8n_notify" {
  statement {
    sid       = "PublishToAlertsTopicOnly"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [local.alerts_topic_arn]
  }
}

resource "aws_iam_role" "n8n_notify" {
  name               = local.n8n_notify_role_name
  description        = "n8n Slack notice: publish to aws-lab-alerts only, assumed from the n8n Pod Identity role (#257)"
  assume_role_policy = data.aws_iam_policy_document.n8n_notify_trust.json
}

resource "aws_iam_role_policy" "n8n_notify" {
  name   = "publish-aws-lab-alerts"
  role   = aws_iam_role.n8n_notify.id
  policy = data.aws_iam_policy_document.n8n_notify.json
}

output "n8n_notify_role_name" {
  description = "n8n 알림 역할 이름(gitops 의 n8n 자격 증명이 계정 ID 와 합쳐 ARN 을 만든다)"
  value       = aws_iam_role.n8n_notify.name
}
