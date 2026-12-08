# 야간 점검(#28 → #250) — EventBridge Scheduler 가 매일 23:00(KST) 점검 Lambda 를 부른다.
#
# - GitHub 예약 실행(nightly-check.yml)은 7 ~ 13시간 늦거나 빠져, 낮에 켜 둔 클러스터를 「남은 자원」으로 알렸다(#250).
#   Scheduler 는 정한 시각에 부르고(시간대 Asia/Seoul), 부르기 실패는 재시도한다.
# - Lambda 는 조회만 한다(읽기 7개). 남은 자원이 있으면 aws-lab-alerts 로 종류 · 개수를 보낸다
#   → 원문 메일 + 경보 요약 Lambda(요약 메일 · Slack). GitHub 이슈는 만들지 않는다(토큰을 두지 않기 위해).
# - 조회 실패는 예외로 끝나고 아래 Errors 경보가 알린다(0개로 잘못 보고하지 않음).
# - 비용: Scheduler 무료 한도 월 1,400만 번 · Lambda 하루 1번(무료 범위). 로그 7일.

locals {
  nightly_check_name = "aws-lab-nightly-check"
}

# ── Lambda 실행 역할(읽기 7개 + 경보 주제 발행만) ───────────────────

data "aws_iam_policy_document" "nightly_check_assume" {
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

resource "aws_iam_role" "nightly_check" {
  name               = local.nightly_check_name
  assume_role_policy = data.aws_iam_policy_document.nightly_check_assume.json
}

data "aws_iam_policy_document" "nightly_check" {
  # 목록 · 조회 API 는 자원 단위 권한을 지원하지 않아 * 이다. 쓰기는 아래 발행 하나뿐.
  statement {
    sid = "ListBillableResources"
    actions = [
      "eks:ListClusters",
      "ec2:DescribeNatGateways",
      "ec2:DescribeInstances",
      "ec2:DescribeVolumes",
      "ec2:DescribeAddresses",
      "elasticloadbalancing:DescribeLoadBalancers",
      "rds:DescribeDBInstances",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "PublishAlertsOnly"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
  }
  # 로그 그룹은 아래에서 Terraform 이 만든다 → CreateLogGroup 권한은 주지 않는다.
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.nightly_check.arn}:*"]
  }
}

resource "aws_iam_role_policy" "nightly_check" {
  name   = "nightly-check"
  role   = aws_iam_role.nightly_check.id
  policy = data.aws_iam_policy_document.nightly_check.json
}

# AWS-0017(고객 관리 키 아님): alert_summary 로그 그룹과 같은 이유. 로그에는 종류별 개수만 남는다.
#trivy:ignore:AWS-0017
resource "aws_cloudwatch_log_group" "nightly_check" {
  name              = "/aws/lambda/${local.nightly_check_name}"
  retention_in_days = 7
}

# ── 함수 ────────────────────────────────────────────────────────
# zip 은 plan 때 만들어진다. output_file_mode 고정 · 줄바꿈 LF(.gitattributes) — Windows · Linux 에서 같은 해시.

data "archive_file" "nightly_check" {
  type             = "zip"
  source_file      = "${path.module}/lambda/nightly_check/index.py"
  output_path      = "${path.module}/.build/nightly_check.zip"
  output_file_mode = "0666"
}

# AWS-0066(X-Ray 추적 끔): 하루 한 번 조회만 하는 함수라 추적으로 얻는 것이 작다.
#trivy:ignore:AWS-0066
resource "aws_lambda_function" "nightly_check" {
  function_name    = local.nightly_check_name
  role             = aws_iam_role.nightly_check.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "index.handler"
  filename         = data.archive_file.nightly_check.output_path
  source_code_hash = data.archive_file.nightly_check.output_base64sha256
  timeout          = 60 # 조회 7번 — 보통 몇 초
  memory_size      = 128

  environment {
    variables = {
      TOPIC_ARN = aws_sns_topic.alerts.arn
    }
  }

  depends_on = [aws_cloudwatch_log_group.nightly_check, aws_iam_role_policy.nightly_check]
}

# Scheduler 는 Lambda 를 비동기로 부른다. 조회가 잠깐 실패하면 한 번 더(발행은 마지막이라 중복 메일 없음).
resource "aws_lambda_function_event_invoke_config" "nightly_check" {
  function_name                = aws_lambda_function.nightly_check.function_name
  maximum_retry_attempts       = 1
  maximum_event_age_in_seconds = 3600
}

# ── 스케줄러 실행 역할(이 함수 부르기만) ───────────────────────────

data "aws_iam_policy_document" "nightly_scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "nightly_scheduler" {
  name               = "${local.nightly_check_name}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.nightly_scheduler_assume.json
}

data "aws_iam_policy_document" "nightly_scheduler" {
  statement {
    sid       = "InvokeNightlyCheckOnly"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.nightly_check.arn]
  }
}

resource "aws_iam_role_policy" "nightly_scheduler" {
  name   = "invoke-nightly-check"
  role   = aws_iam_role.nightly_scheduler.id
  policy = data.aws_iam_policy_document.nightly_scheduler.json
}

# ── 스케줄 ───────────────────────────────────────────────────────

resource "aws_scheduler_schedule" "nightly_check" {
  name        = local.nightly_check_name
  description = "Daily 23:00 KST billable-resource check (#250)"

  schedule_expression          = "cron(0 23 * * ? *)"
  schedule_expression_timezone = "Asia/Seoul"

  # OFF — 정한 시각에 부른다(여유 창을 주면 그 안의 아무 때나 부른다).
  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.nightly_check.arn
    role_arn = aws_iam_role.nightly_scheduler.arn

    # 부르기 실패(제한 등)만 재시도한다. 함수 안의 실패는 위 event_invoke_config 와 아래 경보가 맡는다.
    retry_policy {
      maximum_retry_attempts       = 3
      maximum_event_age_in_seconds = 3600
    }
  }
}

# ── 점검 실패 경보 ─────────────────────────────────────────────────
# 조회 실패 · 발행 실패 · 60초 초과를 「야간 점검 실패」로 안다. ALARM 으로 바뀔 때만 보낸다.
# 실패 이유는 로그 그룹 /aws/lambda/aws-lab-nightly-check(7일)에서 본다.
resource "aws_cloudwatch_metric_alarm" "nightly_check_errors" {
  alarm_name        = "aws-lab-nightly-check-errors"
  alarm_description = "Nightly billable-resource check Lambda failed (#250). The check result is unknown for tonight; see the function log."

  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.nightly_check.function_name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn, aws_sns_topic.alarm_graphs.arn]
}
