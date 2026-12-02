# Container Insights 로그 그룹(#189, 설계 8.1) — 20-cluster 의 관측 애드온(amazon-cloudwatch-observability)이 쓰는 곳.
#
# - 상시 스택에 두는 이유: 20-cluster 는 매일 지운다. 그쪽에 두면 로그 그룹째 지워져 「DOWN 뒤에도 어제 로그를 본다」가 안 된다.
#   애드온에 맡기면 보존 기간이 무기한이다(#112 와 같은 이유) → Terraform 이 먼저 만들고 보존 7일.
# - 이름은 애드온 기본값: /aws/containerinsights/<클러스터 이름>/{application,dataplane,host,performance}.
#   클러스터 이름은 20-cluster 의 var.cluster_name(aws-lab-dev)과 같아야 한다 — 바꾸면 여기도 바꾼다.
# - 애드온을 켜기 전에는 비어 있다(빈 로그 그룹은 요금 없음). 켜면 수집 GB당 0.76달러 · 보관 GB-월 0.0314달러(서울).
# - AWS-0017(고객 관리 키 아님): 30-data 로그 그룹과 같은 이유 — 키 요금 · 권한이 늘고, 보존 7일이다.

locals {
  container_insights_cluster = "aws-lab-dev"
  container_insights_groups  = ["application", "dataplane", "host", "performance"]
}

#trivy:ignore:AWS-0017
resource "aws_cloudwatch_log_group" "container_insights" {
  for_each = toset(local.container_insights_groups)

  name              = "/aws/containerinsights/${local.container_insights_cluster}/${each.key}"
  retention_in_days = 7
}
