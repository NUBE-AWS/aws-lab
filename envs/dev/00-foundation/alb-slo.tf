# ALB SLO 경보(#244 1절) — 낮 동안 입구가 깨지면 알린다(12-08 #248: 세 서비스 503 을 사람이 먼저 알았다).
#
# - ALB 는 매일 UP 에서 LB 컨트롤러가 새로 만들어 지표 차원 LoadBalancer 값이 바뀐다. 이름을 가리키는 경보는 다음 날
#   「데이터 없음」이 되므로, 이름 없이 SCHEMA("AWS/ApplicationELB", LoadBalancer) 전체를 합치는 Metrics Insights 쿼리
#   경보를 쓴다. 계정에 ALB 는 하나라 합쳐도 같은 값이다. 매일 지우지 않는 이 스택에 두어 경보가 늘 남는다.
# - 비율(5xx ÷ 요청 수)이 아니라 건수로 판정한다. 사용자가 적어 비율은 요청 몇 건에도 크게 흔들리고, 경보 하나에
#   Metrics Insights 쿼리 둘을 나누는 식은 공식 문서로 확인되지 않았다. 99% 성공률은 대시보드(#244 2절)에서 본다.
# - 지표 보고 조건(ELB 문서): ELB 5XX 는 0 이 아닐 때만, Target 5XX · 응답 시간은 등록된 대상이 있을 때만 보고된다.
#   밤(DOWN 뒤) · 요청 없는 때는 데이터가 없다 → treat_missing_data = notBreaching.
# - Metrics Insights 에는 백분위 함수가 없다(AVG · MAX 등). 지연은 MAX 로 보고, 튀는 값 하나에 울리지 않게 3구간 연속으로 판정한다.
# - 요금: 쿼리가 분석한 지표 수만큼(지표 하나 · 경보 하나에 월 0.10달러 수준, 시간 단위 비례). LoadBalancer 차원만 있는 지표라
#   ALB 하나 = 지표 하나, 밤에는 0 개.
# - 보낼 곳은 다른 CloudWatch 경보와 같다: aws-lab-alerts(요약 → Slack ops) · aws-lab-alarm-graphs(그래프 카드).
#   ALARM 으로 바뀔 때만 보낸다. 요약 Lambda 는 Metrics Insights 경보에 지표 이름(Trigger.MetricName)이 없어 경보 이름으로 구분한다.

locals {
  alb_slo_actions = [aws_sns_topic.alerts.arn, aws_sns_topic.alarm_graphs.arn]
}

# 입구 5xx — ALB 가 직접 돌려준 5xx. 대상이 없거나 모두 비정상이면(#248 유형) 여기서 잡힌다.
resource "aws_cloudwatch_metric_alarm" "alb_elb_5xx" {
  alarm_name        = "aws-lab-alb-elb-5xx"
  alarm_description = "ALB returned 5xx itself (no healthy target, e.g. #248). Sum over all ALBs via Metrics Insights (#244)."

  metric_query {
    id          = "q1"
    expression  = "SELECT SUM(HTTPCode_ELB_5XX_Count) FROM SCHEMA(\"AWS/ApplicationELB\", LoadBalancer)"
    period      = 300
    return_data = true
  }

  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alb_slo_actions
}

# 앱 5xx — 파드(대상)가 돌려준 5xx. 배포 · 재시작 중 잠깐의 오류에 울리지 않게 2구간 연속.
resource "aws_cloudwatch_metric_alarm" "alb_target_5xx" {
  alarm_name        = "aws-lab-alb-target-5xx"
  alarm_description = "Targets (app pods) returned 5xx through the ALB for 10 minutes. Sum over all ALBs via Metrics Insights (#244)."

  metric_query {
    id          = "q1"
    expression  = "SELECT SUM(HTTPCode_Target_5XX_Count) FROM SCHEMA(\"AWS/ApplicationELB\", LoadBalancer)"
    period      = 300
    return_data = true
  }

  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alb_slo_actions
}

# 응답 지연 — 대상 응답 시간(초)의 최댓값. 임시 기준 2초: #240 부하 시험 p95 가 약 8ms 라 넉넉하게 잡고, 운영하며 조정한다.
resource "aws_cloudwatch_metric_alarm" "alb_slow" {
  alarm_name        = "aws-lab-alb-slow"
  alarm_description = "Max target response time over 2s for 15 minutes. Max over all ALBs via Metrics Insights (#244); provisional threshold."

  metric_query {
    id          = "q1"
    expression  = "SELECT MAX(TargetResponseTime) FROM SCHEMA(\"AWS/ApplicationELB\", LoadBalancer)"
    period      = 300
    return_data = true
  }

  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 2
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alb_slo_actions
}
