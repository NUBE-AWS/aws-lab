# DB 경보(#187, 설계 8.1) — PostgreSQL(NetBox · n8n) · MariaDB(GLPI) 각각 CPU · 저장 공간.
#
# - 보내는 곳: SNS aws-lab-alerts(00-foundation). 원문 메일 + 경보 요약 Lambda(「CloudWatch 경보」 종류) → 요약 메일 · Slack.
#   그리고 aws-lab-alarm-graphs(#209) → Chatbot 이 Slack 운영 채널에 지표 그래프.
# - ALARM 으로 바뀔 때만 보낸다(OK 복귀는 보내지 않음 — 메일 · Slack 소음을 줄임). 상태는 콘솔 · CLI 로 본다.
# - treat_missing_data = notBreaching: 아침에 DB 가 막 만들어지는 동안 · 밤에 지워진 뒤 지표가 없는 것은 정상이다.
#   이 경보들은 이 스택과 함께 매일 만들고 지운다(경보 1개 월 0.10달러, 서울 — 켜 둔 시간만큼만).
# - 기준값
#   - CPU 평균 > 80% 5분 × 3번 연속: db.t4g 는 버스트 크레딧 방식 — 계속 높으면 크레딧이 떨어져 느려지고 앱이 시간 초과된다.
#     한 번 튄 값(아침 마이그레이션 등)으로는 울리지 않게 15분 연속.
#   - 남은 저장 공간 < 2 GiB(5분 최솟값 1번): 20 GiB 이고 자동 증설을 켜지 않았다(설계 6.1) — 꽉 차면 DB 가 쓰기를 멈춘다.

locals {
  alerts_topic_arn = data.terraform_remote_state.foundation.outputs.alerts_topic_arn
  # 경보 그래프(#209) — 00-foundation 이 먼저 apply 되기 전(이 출력이 없을 때)에도 plan 이 깨지지 않게 try.
  alarm_actions = compact([local.alerts_topic_arn, try(data.terraform_remote_state.foundation.outputs.alarm_graphs_topic_arn, "")])

  db_alarm_targets = {
    postgres = aws_db_instance.postgres.identifier
    mariadb  = aws_db_instance.mariadb.identifier
  }
}

resource "aws_cloudwatch_metric_alarm" "db_cpu_high" {
  for_each = local.db_alarm_targets

  alarm_name        = "${each.value}-cpu-high"
  alarm_description = "RDS ${each.value}: CPU average above 80% for 15 minutes (#187). Burst credits may run out and apps may time out."

  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 80
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "db_storage_low" {
  for_each = local.db_alarm_targets

  alarm_name        = "${each.value}-storage-low"
  alarm_description = "RDS ${each.value}: free storage below 2 GiB (#187). Storage autoscaling is off; a full disk stops writes."

  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = each.value }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "LessThanThreshold"
  threshold           = 2 * 1024 * 1024 * 1024 # 바이트
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_actions
}
