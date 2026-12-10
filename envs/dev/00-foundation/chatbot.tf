# 경보 그래프를 Slack 으로(#209) — Amazon Q Developer in chat applications(옛 AWS Chatbot).
#
# - 경보 요약 Lambda(#173)는 글 요약만 보낸다. CloudWatch 경보는 「언제부터 얼마나」가 그래프로 보여야 빨리 판단하므로,
#   AWS 관리형 Chatbot 이 SNS 로 받은 CloudWatch 경보를 지표 그래프 그림과 함께 Slack 에 올리게 한다. 추가 요금 없음.
# - 새 주제 aws-lab-alarm-graphs 를 따로 둔다 — CloudWatch 경보만 aws-lab-alerts 와 함께 여기에도 보낸다.
#   aws-lab-alerts 를 그대로 연결하면 보안 · 비용 경보까지 Slack 에 두 번(요약 + Chatbot) 온다.
# - 채널은 운영 채널(경보 요약의 ops 와 같은 채널) — 요약 글과 그래프가 나란히 온다.
# - 워크스페이스 · 채널 ID 는 공개 저장소에 적지 않는다: CI 는 GitHub Secrets → TF_VAR_*, 로컬은 Git 제외 *.auto.tfvars.
#   값이 없으면 plan 이 「No value for required variable」로 멈춘다(빈 값으로 채널 설정을 지우는 일이 없게).
# - 사람이 먼저: 콘솔 「Configure new client → Slack」으로 워크스페이스를 승인해야 채널 설정을 만들 수 있다(docs/operations.md).

# 주제 암호화(AWS-0095)는 하지 않는다 — aws-lab-alerts 와 같은 이유(CloudWatch 가 CMK 없이 발행, 내용은 경보 문구뿐).
#trivy:ignore:AWS-0095
resource "aws_sns_topic" "alarm_graphs" {
  name = "aws-lab-alarm-graphs"
}

data "aws_iam_policy_document" "alarm_graphs" {
  # 계정 안에서의 관리 — 주제 정책을 직접 쓰면 AWS 기본 정책을 대신하므로 다시 적는다(alerts.tf 와 같음).
  # Chatbot 은 이 권한으로 구독을 만든다(채널 설정을 만드는 쪽 — 이 계정의 apply 역할 · 사람).
  statement {
    sid = "AccountOwner"
    actions = [
      "SNS:GetTopicAttributes",
      "SNS:SetTopicAttributes",
      "SNS:AddPermission",
      "SNS:RemovePermission",
      "SNS:DeleteTopic",
      "SNS:Subscribe",
      "SNS:ListSubscriptionsByTopic",
      "SNS:Publish",
    ]
    resources = [aws_sns_topic.alarm_graphs.arn]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceOwner"
      values   = [local.account_id]
    }
  }

  # CloudWatch 경보만 발행 — 이 계정의 경보로 제한.
  statement {
    sid       = "AllowAlarmPublish"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alarm_graphs.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alarm_graphs" {
  arn    = aws_sns_topic.alarm_graphs.arn
  policy = data.aws_iam_policy_document.alarm_graphs.json
}

# 채널 역할 — Chatbot 이 맡아 경보 그래프를 그린다. 문서(chatbot-iam-policies)의 「Notification permissions」 템플릿과 같은
# CloudWatch 읽기만 준다(그래프 데이터 · 경보 내용). Slack 에서 명령을 실행하는 권한은 주지 않는다.
data "aws_iam_policy_document" "chatbot_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["chatbot.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "chatbot" {
  name               = "aws-lab-chatbot"
  description        = "Amazon Q Developer in chat applications: render CloudWatch alarm graphs in Slack (#209)"
  assume_role_policy = data.aws_iam_policy_document.chatbot_trust.json
}

# Trivy AWS-0057(자원 *): CloudWatch Describe · Get · List 는 그래프용 지표 조회라 자원을 좁힐 수 없다(문서 템플릿과 같음).
data "aws_iam_policy_document" "chatbot_notifications" {
  statement {
    sid = "NotificationsOnly"
    actions = [
      "cloudwatch:Describe*",
      "cloudwatch:Get*",
      "cloudwatch:List*",
    ]
    resources = ["*"]
  }
}

#trivy:ignore:AWS-0057
resource "aws_iam_role_policy" "chatbot_notifications" {
  name   = "notifications-only"
  role   = aws_iam_role.chatbot.id
  policy = data.aws_iam_policy_document.chatbot_notifications.json
}

# Chatbot API 는 서울 리전에 없다(2026-12-02 CLI: chatbot.ap-northeast-2 연결 불가, us-east-2 · us-west-2 응답) →
# 이 리소스만 us-west-2 provider 로 만든다. 채널 설정은 전역이고, 구독하는 SNS 주제는 서울에 그대로 둔다.
resource "aws_chatbot_slack_channel_configuration" "alarm_graphs" {
  provider = aws.us_west_2

  configuration_name = "aws-lab-alarm-graphs"
  iam_role_arn       = aws_iam_role.chatbot.arn
  slack_team_id      = var.slack_team_id
  slack_channel_id   = var.slack_graph_channel_id
  sns_topic_arns     = [aws_sns_topic.alarm_graphs.arn]

  # 가드레일을 비우면 AdministratorAccess 가 기본이다(provider 문서) — 반드시 좁힌다. 실제 권한은 역할 ∩ 가드레일.
  guardrail_policy_arns = ["arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"]
  # Slack 사용자가 명령을 실행하려면 각자 역할이 있어야 한다(채널 역할을 빌려 쓰지 못하게).
  user_authorization_required = true
  logging_level               = "ERROR"
}
