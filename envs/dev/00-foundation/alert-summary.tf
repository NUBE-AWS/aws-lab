# 경보 요약 Lambda (#173, 2026-12-02 결정) — aws-lab-alerts 경보를 Claude 로 한국어 설명해 요약 전용 주제로 보낸다.
#
#   경보 출처 → SNS aws-lab-alerts ─→ 원문 메일(그대로)
#                                 └→ Lambda aws-lab-alert-summary → SNS aws-lab-alerts-summary → 같은 그룹 메일
#
# - 00-foundation(상시)에 두는 이유: 클러스터가 꺼진 밤의 경보도 요약한다. VPC 밖 — 인터넷으로 바로 나가 NAT 가 필요 없다.
# - 요약 전용 주제를 따로 둔다: Lambda 가 aws-lab-alerts 로 다시 보내면 자기 자신을 다시 부른다(무한 반복).
#   요약 주제에는 Lambda 구독을 두지 않는다.
# - 키: aws-lab/n8n/n8n/anthropic-api-key(app-secrets.tf, n8n 과 함께 씀) — 이 ARN 하나만 읽는다. 값은 사람이 넣음.
# - 바깥으로 보내는 값: 경보 종류별 허용 목록의 필드만, 한 번 더 가려서(lambda/alert_summary/index.py 머리말).
#   관리자 IP · IAM 사용자 이름 · 액세스 키 ID · 계정 ID 는 보내지 않는다.
# - 재시도: 바깥 재시도 0(중복 메일 방지). Anthropic 실패는 함수 안에서 한 번 재시도 → 「요약 실패」 메일.
# - 동시 실행: 예약하지 않는다 — 이 계정 한도가 10 이라 예약하면 거부된다(#173 검토 3). 비용 상한은 Anthropic 콘솔 월 한도 +
#   max_tokens 600.
# - 비용: Lambda · SNS 는 무료 범위 수준. API 요금은 AWS 크레딧이 아니라 Anthropic 계정 청구.
# - 메일 구독: Terraform 밖(#26 — 메일 주소를 공개 저장소에 두지 않음). docs/operations.md 「경보 메일 구독」.
# - Slack(#182): 메일을 보낸 뒤 같은 내용을 Incoming Webhook 으로도 보낸다. Webhook URL 은 아래 빈 비밀에 사람이 넣는다.

locals {
  alert_summary_name = "aws-lab-alert-summary"
  anthropic_key_arn  = aws_secretsmanager_secret.app["n8n-anthropic-api-key"].arn
}

# ── Slack Webhook URL 빈 비밀(#182) ───────────────────────────────
# - 이름을 aws-lab/ 접두어 밖에 둔다: External Secrets 역할이 aws-lab/* 를 통째로 읽기 때문(20-cluster/pod-identity.tf).
#   클러스터는 이 값을 쓸 일이 없다 → 이 Lambda 역할만 읽는 비밀. (URL 을 알면 누구나 그 채널에 글을 쓸 수 있다 — 가짜 경보)
# - 값(URL)은 사람이 넣는다(docs/operations.md). 값이 없으면 Lambda 는 Slack 을 건너뛰고 메일만 보낸다.
# - 00-foundation(상시) — 삭제 대기 30일 동안 같은 이름을 다시 만들 수 없어 매일 지우는 스택에 두지 않는다(app-secrets.tf 와 같음).
# - 암호화는 AWS 관리형 키(app-secrets.tf 의 #80 결정과 같은 이유). 비용 월 0.40달러.
#trivy:ignore:AWS-0098
resource "aws_secretsmanager_secret" "slack_webhook" {
  name        = "aws-lab-alerts/slack-webhook-url"
  description = "Slack Incoming Webhook URL for alert summaries (read only by the alert-summary Lambda). Value is set by a person, not Terraform."
}

# ── 요약 전용 주제 ───────────────────────────────────────────────
# 암호화(AWS-0095)는 aws-lab-alerts 와 같은 이유로 하지 않는다. 내용은 가린 필드와 요약 문구뿐이다.
#trivy:ignore:AWS-0095
resource "aws_sns_topic" "alerts_summary" {
  name = "aws-lab-alerts-summary"
}

data "aws_iam_policy_document" "alerts_summary" {
  # 계정 안의 관리(구독 등) — 발행(Publish)은 넣지 않는다.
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
    ]
    resources = [aws_sns_topic.alerts_summary.arn]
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

  statement {
    sid       = "AllowSummaryLambdaPublish"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts_summary.arn]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.alert_summary.arn]
    }
  }

  # Lambda 역할 말고는 발행 금지 — 「[요약] … 무시해도 됨」 같은 가짜 요약 메일을 다른 신원이 보내지 못하게.
  # 관리자 권한이 있어도 막힌다(명시적 거부). 시험 발행은 aws-lab-alerts 로 한다.
  statement {
    sid       = "DenyOtherPublish"
    effect    = "Deny"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.alerts_summary.arn]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotEquals"
      variable = "aws:PrincipalArn"
      values   = [aws_iam_role.alert_summary.arn]
    }
  }
}

resource "aws_sns_topic_policy" "alerts_summary" {
  arn    = aws_sns_topic.alerts_summary.arn
  policy = data.aws_iam_policy_document.alerts_summary.json
}

# ── 실행 역할(최소 권한) ─────────────────────────────────────────

data "aws_iam_policy_document" "alert_summary_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "alert_summary" {
  name               = local.alert_summary_name
  assume_role_policy = data.aws_iam_policy_document.alert_summary_assume.json
}

data "aws_iam_policy_document" "alert_summary" {
  statement {
    sid       = "ReadAnthropicKeyOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.anthropic_key_arn]
  }
  statement {
    sid       = "ReadSlackWebhookOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.slack_webhook.arn]
  }
  statement {
    sid       = "PublishSummaryOnly"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts_summary.arn]
  }
  # 로그 그룹은 아래에서 Terraform 이 만든다 → CreateLogGroup 권한은 주지 않는다.
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.alert_summary.arn}:*"]
  }
}

resource "aws_iam_role_policy" "alert_summary" {
  name   = "alert-summary"
  role   = aws_iam_role.alert_summary.id
  policy = data.aws_iam_policy_document.alert_summary.json
}

# ── 로그 그룹(#112 와 같은 이유로 Terraform 이 먼저 만듦 — Lambda 에 맡기면 보존 무기한) ──
# AWS-0017(고객 관리 키 아님): 30-data 로그 그룹과 같은 이유. 로그에는 경보 종류 · 결과 · 토큰 수만 남는다.
#trivy:ignore:AWS-0017
resource "aws_cloudwatch_log_group" "alert_summary" {
  name              = "/aws/lambda/${local.alert_summary_name}"
  retention_in_days = 7
}

# ── 함수 ────────────────────────────────────────────────────────
# zip 은 plan 때 만들어진다(CI 는 plan · apply 가 같은 작업이라 apply 때도 남아 있음). output_file_mode 고정 —
# Windows · Linux 에서 같은 해시가 나오게(줄바꿈은 .gitattributes 가 LF 로 고정).
data "archive_file" "alert_summary" {
  type             = "zip"
  source_file      = "${path.module}/lambda/alert_summary/index.py"
  output_path      = "${path.module}/.build/alert_summary.zip"
  output_file_mode = "0666"
}

# AWS-0066(X-Ray 추적 끔): 호출 1개짜리 함수라 추적으로 얻는 것이 작고, 추적 데이터에 요청 정보가 더 남는다.
#trivy:ignore:AWS-0066
resource "aws_lambda_function" "alert_summary" {
  function_name    = local.alert_summary_name
  role             = aws_iam_role.alert_summary.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "index.handler"
  filename         = data.archive_file.alert_summary.output_path
  source_code_hash = data.archive_file.alert_summary.output_base64sha256
  timeout          = 60 # Anthropic 20초 × 2번 + 대기 5초 + Slack 5초
  memory_size      = 128

  environment {
    variables = {
      SECRET_ID         = local.anthropic_key_arn
      SUMMARY_TOPIC_ARN = aws_sns_topic.alerts_summary.arn
      SLACK_SECRET_ID   = aws_secretsmanager_secret.slack_webhook.arn
      MODEL             = var.alert_summary_model
      MAX_TOKENS        = "600"
    }
  }

  depends_on = [aws_cloudwatch_log_group.alert_summary, aws_iam_role_policy.alert_summary]
}

# 비동기 호출 실패 시 바깥 재시도 0 — 기본 2번이면 같은 요약 메일이 최대 3통.
resource "aws_lambda_function_event_invoke_config" "alert_summary" {
  function_name                = aws_lambda_function.alert_summary.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 3600
}

# ── aws-lab-alerts → Lambda ─────────────────────────────────────

resource "aws_lambda_permission" "alert_summary_sns" {
  statement_id  = "AllowAlertsTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.alert_summary.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alerts.arn
}

resource "aws_sns_topic_subscription" "alert_summary" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.alert_summary.arn

  depends_on = [aws_lambda_permission.alert_summary_sns]
}

# ── Lambda 자체 실패 경보(#187 · #180 B안) ─────────────────────────
# 함수 안에서 처리하지 못한 실패(요약 주제 발행 실패 · 60초 초과 등, #180 표 2 · 5)를 「Lambda 실패」 경보로 안다.
# - 보내는 곳은 aws-lab-alerts — 원문 메일은 이 Lambda 와 상관없이 구독자에게 바로 간다. 이 경보가 다시 Lambda 를 불러
#   또 실패해도 경보 상태가 이미 ALARM 이라 새 알림은 없다(무한 반복 없음).
# - ALARM 으로 바뀔 때만 보낸다. 실패 이유는 로그 그룹 /aws/lambda/aws-lab-alert-summary(7일)에서 본다.
resource "aws_cloudwatch_metric_alarm" "alert_summary_errors" {
  alarm_name        = "aws-lab-alert-summary-errors"
  alarm_description = "Alert-summary Lambda failed at least once in 5 minutes (#187, #180). Original alert mails are unaffected; check the function log."

  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.alert_summary.function_name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"

  # aws-lab-alarm-graphs: Slack 운영 채널에 지표 그래프(#209, chatbot.tf).
  alarm_actions = [aws_sns_topic.alerts.arn, aws_sns_topic.alarm_graphs.arn]
}
