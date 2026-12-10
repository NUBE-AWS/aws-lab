# 월 예산(설계 4.1 · 8.3, #44 PR 5) — 콘솔에서 만든 예산 「EKS Project」를 그대로 가져와 코드로 관리한다.
# - 한도 · 알림을 바꾸면 PR 로 이력이 남는다.
# - 알림 수신은 메일 주소 대신 SNS 주제 aws-lab-alerts(alerts.tf, 주제 정책이 budgets.amazonaws.com 발행 허용).
#   메일 주소를 코드에 적으면 공개 저장소에 올라간다. 메일은 각자 SNS 구독으로 받는다(docs/operations.md 「경보 메일 구독」).
# - 요금: 예산 2개까지 무료, 알림도 무료. 예산 동작(Budget Actions)은 두지 않는다.
# - Budgets 알림은 하루 최대 세 번 갱신되어 늦다 → 매일 지울 자원이 남았는지는 nightly-check 가 본다(#28).
# - 이름을 바꾸면 예산이 다시 만들어진다(이력 · 예측이 처음부터) — 콘솔에서 만든 이름 그대로 둔다.

# 콘솔 예산을 상태로 가져온다. import 가 끝난 뒤에는 이 블록이 있어도 아무 일도 하지 않는다(지워도 된다).
# ID 형식은 「계정 ID:예산 이름」 — 계정 ID 는 코드에 적지 않고 조회한 값으로 만든다.
import {
  to = aws_budgets_budget.monthly
  id = "${local.account_id}:EKS Project"
}

resource "aws_budgets_budget" "monthly" {
  name         = "EKS Project"
  budget_type  = "COST"
  limit_amount = "100.0"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # 콘솔 예산의 설정을 그대로 옮긴 것 — 빠뜨리면 apply 가 지운다(import 때 plan 으로 확인).
  billing_view_arn = "arn:aws:billing::${local.account_id}:billingview/primary"
  metrics          = ["UnblendedCost"]

  # 크레딧 · 환불을 빼고 센다(크레딧 적용 전 사용액). 이 필터가 없으면 크레딧이 사용액을 상쇄해
  # 실제로는 크레딧을 쓰고 있어도 알림이 거의 울리지 않는다.
  filter_expression {
    not {
      dimensions {
        key    = "RECORD_TYPE"
        values = ["Credit", "Refund"]
      }
    }
  }

  # 실제 사용 85% — 한도 전에 한 번 알린다.
  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 85
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.alerts.arn]
  }

  # 실제 사용 100% — 한도를 넘었다.
  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 100
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.alerts.arn]
  }

  # 예측 100% — 이대로 가면 이번 달 한도를 넘는다.
  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 100
    threshold_type            = "PERCENTAGE"
    notification_type         = "FORECASTED"
    subscriber_sns_topic_arns = [aws_sns_topic.alerts.arn]
  }
}
