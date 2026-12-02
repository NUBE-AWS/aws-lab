# AWS 쪽 사건 → SNS aws-lab-alerts (#203): RDS 이벤트 · AWS Health
#
# 원문 메일 + 경보 요약 Lambda(「RDS DB Instance Event」 · 「AWS Health Event」 종류, Slack ops 채널).
# 원칙: 「사람이 무언가를 해야 하는 것」만(경보 피로 방지).
#
# 상시 스택(00-foundation)에 두는 이유:
# - SNS 발행 역할(watch.tf aws-lab-eventbridge-sns)의 신뢰가 규칙 ARN 목록이다. 30-data 에 두면 매일 생기고 지워지는
#   다른 스택의 규칙 ARN 을 이 스택이 알아야 한다.
# - 규칙은 DB 가 없을 때 아무것에도 맞지 않을 뿐이고 무료. 밤 DOWN 때 DB 삭제 실패(failure)도 잡는다.
#
# RDS: 대상은 이름이 aws-lab-dev- 로 시작하는 인스턴스(30-data 의 pg · maria — 이름이 늘어도 그대로).
# - 범주는 failover · failure · low storage · maintenance 만. creation · deletion · backup · notification 은 매일
#   생성 · 삭제 때마다 오므로 뺀다 — notification 은 며칠 지켜본 뒤 필요하면 더한다.
# Health: issue(서비스 장애) · scheduledChange(예정 작업) · accountNotification(계정 공지).
# - 서울 리전 이벤트는 서울 버스로, 글로벌 서비스 · 계정 전체 이벤트는 us-east-1 버스로 온다 →
#   us-east-1 규칙이 서울 버스로 넘기고(전달 역할) 서울 규칙이 SNS 로 보낸다(watch.tf 콘솔 로그인 규칙과 같은 방식).
#
# 요금: AWS 서비스 이벤트를 규칙이 받는 것 · 리전 간 전달(맞는 이벤트만)은 사실상 0. SNS 메일 월 1,000건 무료.
# 한계: 패턴 필드 이름이 틀려도 validate 는 통과한다 → 적용 뒤 test-event-pattern 으로 확인(#203).

locals {
  rds_event_pattern = {
    source        = ["aws.rds"]
    "detail-type" = ["RDS DB Instance Event"]
    detail = {
      SourceIdentifier = [{ prefix = "aws-lab-dev-" }]
      EventCategories  = ["failover", "failure", "low storage", "maintenance"]
    }
  }

  health_event_pattern = {
    source        = ["aws.health"]
    "detail-type" = ["AWS Health Event"]
    detail = {
      eventTypeCategory = ["issue", "scheduledChange", "accountNotification"]
    }
  }
}

# ── 서울: RDS 이벤트 → SNS ───────────────────────────────────────
resource "aws_cloudwatch_event_rule" "rds_event" {
  name          = "aws-lab-rds-event"
  description   = "RDS instance failover / failure / low storage / maintenance (aws-lab-dev-*)"
  state         = "ENABLED"
  event_pattern = jsonencode(local.rds_event_pattern)
}

resource "aws_cloudwatch_event_target" "rds_event" {
  rule      = aws_cloudwatch_event_rule.rds_event.name
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.eventbridge_sns.arn
}

# ── 서울: AWS Health(서울 이벤트 + us-east-1 에서 넘어온 이벤트) → SNS ─────
resource "aws_cloudwatch_event_rule" "health" {
  name          = "aws-lab-health"
  description   = "AWS Health issue / scheduledChange / accountNotification (Seoul + forwarded from us-east-1)"
  state         = "ENABLED"
  event_pattern = jsonencode(local.health_event_pattern)
}

resource "aws_cloudwatch_event_target" "health" {
  rule      = aws_cloudwatch_event_rule.health.name
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.eventbridge_sns.arn
}

# ── us-east-1: AWS Health(글로벌 · 계정 전체) → 서울 버스 ──────────────
resource "aws_cloudwatch_event_rule" "health_global" {
  provider = aws.us_east_1

  name          = "aws-lab-health-global"
  description   = "AWS Health events delivered to us-east-1 (global services, account-wide). Forwards to the Seoul default event bus."
  state         = "ENABLED"
  event_pattern = jsonencode(local.health_event_pattern)
}

resource "aws_cloudwatch_event_target" "health_global" {
  provider = aws.us_east_1

  rule      = aws_cloudwatch_event_rule.health_global.name
  target_id = "seoul-bus"
  arn       = local.seoul_bus_arn
  role_arn  = aws_iam_role.eventbridge_forward.arn
}
