# 클러스터 경보 3개(#189 「켜기로 하면 경보 추가」, 2026-12-03 결정) — Container Insights 지표(클러스터 합계, 차원 ClusterName).
#
# - 스위치 var.enable_cloudwatch_observability 가 켜져 있을 때만 만든다(지표가 없으면 경보가 의미 없음).
# - 보내는 곳: aws-lab-alerts(원문 메일 + 경보 요약 Lambda → 요약 메일 · Slack 운영 채널) + aws-lab-alarm-graphs(Chatbot 그래프, #209).
#   30-data 의 DB 경보와 같은 두 곳. ALARM 으로 바뀔 때만 보낸다(OK 복귀는 보내지 않음 — 소음을 줄임).
# - treat_missing_data = notBreaching: 매일 DOWN 뒤 · UP 직후 지표가 없는 것은 정상.
# - 지표 이름 · 차원은 2026-12-03 켜진 클러스터에서 list-metrics 로 확인(enhanced observability, 애드온 v8.0.1).
#   pod_number_of_container_restarts 는 본 컨테이너 재시작만 센다 — init 컨테이너 실패(12-03 n8n)는 안 잡혀서
#   「시작 못 한 파드」(pod_status_pending)를 따로 둔다: 12-03 n8n 장애(10:30 ~ 10:55) 동안 이 값이 1 로 이어졌다.

locals {
  ci_alarm_actions = var.enable_cloudwatch_observability ? compact([
    local.foundation.alerts_topic_arn,
    try(local.foundation.alarm_graphs_topic_arn, ""),
  ]) : []
  ci_alarm_dimensions = { ClusterName = var.cluster_name }
}

# 1) 시작하지 못하고 머무는 파드 — init 실패 · 이미지 pull 실패 · 배치 불가. 아침 UP 때 노드를 기다리는 몇 분은 넘기도록 15분.
resource "aws_cloudwatch_metric_alarm" "pods_pending" {
  count = var.enable_cloudwatch_observability ? 1 : 0

  alarm_name        = "${var.cluster_name}-pods-pending"
  alarm_description = "EKS ${var.cluster_name}: at least one pod stuck Pending for 15 minutes (init failure, image pull, unschedulable) (#189). Check kubectl get pods -A."

  namespace           = "ContainerInsights"
  metric_name         = "pod_status_pending"
  dimensions          = local.ci_alarm_dimensions
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"

  alarm_actions = local.ci_alarm_actions
}

# 2) 컨테이너 반복 재시작(살아 있는 파드들의 누적 재시작 수 합계) — CrashLoop · OOM 반복. 파드가 교체되면 값이 내려간다.
resource "aws_cloudwatch_metric_alarm" "container_restarts" {
  count = var.enable_cloudwatch_observability ? 1 : 0

  alarm_name        = "${var.cluster_name}-container-restarts"
  alarm_description = "EKS ${var.cluster_name}: containers restarted 5+ times in total (crash loop or repeated OOM) for 10 minutes (#189). Check pod restarts and previous logs."

  namespace           = "ContainerInsights"
  metric_name         = "pod_number_of_container_restarts"
  dimensions          = local.ci_alarm_dimensions
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  treat_missing_data  = "notBreaching"

  alarm_actions = local.ci_alarm_actions
}

# 3) 노드 장애(NotReady) — 시스템 노드 · Karpenter 노드 모두. 노드가 새로 합류하는 1 ~ 2분은 넘기도록 10분.
resource "aws_cloudwatch_metric_alarm" "nodes_failed" {
  count = var.enable_cloudwatch_observability ? 1 : 0

  alarm_name        = "${var.cluster_name}-nodes-failed"
  alarm_description = "EKS ${var.cluster_name}: at least one node not ready for 10 minutes (#189). Check kubectl get nodes and Karpenter events."

  namespace           = "ContainerInsights"
  metric_name         = "cluster_failed_node_count"
  dimensions          = local.ci_alarm_dimensions
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"

  alarm_actions = local.ci_alarm_actions
}
