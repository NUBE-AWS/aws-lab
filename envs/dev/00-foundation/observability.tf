# 관측 화면(#244 2 · 3절) — 「무엇을 보고 장애를 아는가」에 한 화면과 저장된 로그 검색으로 답한다.
#
# 대시보드 aws-lab(CloudWatch)
# - 위에서 아래로 입구(ALB) → 클러스터(Container Insights) → DB(RDS) 순서. 장애를 볼 때 바깥에서 안으로 좁혀 간다.
# - ALB 위젯은 ALB 이름을 적지 않고 SEARCH 식으로 찾는다. ALB 는 매일 UP 에서 새로 만들어져 이름 · 해시가 바뀌고(#244 1절),
#   고정 이름을 적으면 다음 날부터 빈 그래프가 된다. 공개 저장소에 자원 ID 가 남지 않는 이점도 있다.
#   SEARCH 는 대시보드에서는 백분위(p95)도 된다 — 경보(alb-slo.tf, Metrics Insights)는 MAX 만 되는 것과 다르다.
# - 성공률 = 100 × (1 − 5xx ÷ 요청 수). 요청이 없는 구간은 비운다(IF req > 0). 5xx 가 없는 구간은 FILL 로 0 을 채운다 —
#   ELB 5XX 는 0 일 때 보고되지 않는다. 식은 2026-12-09 get-metric-data 로 확인했다(FILL 없이 나누면 InternalError).
# - 클러스터 · RDS 이름은 고정 값(20-cluster var.cluster_name, 30-data 식별자)이라 그대로 적는다. 바꾸면 여기도 바꾼다.
# - 밤(DOWN 뒤)에는 데이터가 없다. 지표 보존 기간 동안은 지난 날짜를 골라 볼 수 있다.
# - 요금: 계정의 대시보드가 이것 하나라 무료 범위(대시보드 3개 · 지표 50개) 안이다. 대시보드를 더 만들면 하나에 월 3달러.
#
# Logs Insights 저장 쿼리(콘솔 Logs Insights → 「Saved queries」의 aws-lab 폴더)
# - 앱 로그는 Container Insights application 그룹(container-insights-logs.tf, 보존 7일). 레코드는 JSON 이고,
#   본문은 log, 위치는 kubernetes.namespace_name · kubernetes.pod_name.
# - 접근 로그 형식(2026-12-09 확인): GLPI(Apache combined) `"GET … HTTP/1.1" 200 5927 …`, NetBox(granian) `"GET … HTTP/1.1" 200 16.033`.
#   둘 다 닫는 따옴표 뒤가 상태 코드라 같은 parse 로 읽는다. n8n 은 접근 로그를 쓰지 않는다.
# - NetworkPolicy 거부 판정은 판정 기록 스위치(#102, 20-cluster vpc-cni.tf)를 켠 날에만 /aws/eks/<클러스터>/cluster 그룹에 생긴다.
#   이 그룹은 20-cluster 가 만들고 매일 지우므로 쿼리에 묶지 않고, 쿼리 첫 줄 주석에 그룹을 적어 콘솔에서 고르게 한다.
# - 요금: 저장 쿼리는 무료. 실행할 때 검색한 양만큼(서울 GB당 약 0.0076달러).

locals {
  obs_cluster   = local.container_insights_cluster
  obs_databases = ["aws-lab-dev-pg", "aws-lab-dev-maria"]
  obs_alb       = "{AWS/ApplicationELB,LoadBalancer}"
  obs_alb_tg    = "{AWS/ApplicationELB,LoadBalancer,TargetGroup}"
  obs_ci_ns     = "{ContainerInsights,ClusterName,Namespace}"
  obs_ci_pod    = "{ContainerInsights,ClusterName,Namespace,PodName}"

  # 위젯 하나 — 시계열 그래프. metrics 는 CloudWatch 대시보드 본문 형식 그대로.
  obs_graph = {
    type   = "metric"
    height = 6
  }
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "aws-lab"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "text"
        x      = 0
        y      = 0
        width  = 24
        height = 2
        properties = {
          markdown = "## aws-lab — 입구 → 클러스터 → DB\nALB 는 매일 새로 만들어져 이름 없이 검색(SEARCH)으로 찾습니다. 경보 기준은 `alb-slo.tf`, 로그 검색은 Logs Insights 저장 쿼리 `aws-lab/` 폴더(#244). 밤(DOWN 뒤)에는 데이터가 없습니다."
        }
      },

      # ── 입구(ALB)
      merge(local.obs_graph, {
        x     = 0
        y     = 2
        width = 8
        properties = {
          title  = "ALB 요청 수 (5분 합계)"
          region = var.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 300
          metrics = [
            [{ id = "req", label = "요청", expression = "SUM(SEARCH('${local.obs_alb} MetricName=\"RequestCount\"', 'Sum', 300))" }],
          ]
        }
      }),
      merge(local.obs_graph, {
        x     = 8
        y     = 2
        width = 8
        properties = {
          title  = "ALB 5xx 건수 (5분 합계)"
          region = var.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 300
          metrics = [
            [{ id = "elb5", label = "입구(ALB) 5xx — 대상 없음 · 모두 비정상", expression = "SUM(SEARCH('${local.obs_alb} MetricName=\"HTTPCode_ELB_5XX_Count\"', 'Sum', 300))" }],
            [{ id = "tgt5", label = "앱(대상) 5xx", expression = "SUM(SEARCH('${local.obs_alb} MetricName=\"HTTPCode_Target_5XX_Count\"', 'Sum', 300))" }],
          ]
          annotations = { horizontal = [{ label = "경보 기준 5건", value = 5 }] }
        }
      }),
      merge(local.obs_graph, {
        x     = 16
        y     = 2
        width = 8
        properties = {
          title  = "성공률 % (목표 99)"
          region = var.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 300
          yAxis  = { left = { min = 90, max = 100 } }
          metrics = [
            [{ id = "r", visible = false, expression = "SUM(SEARCH('${local.obs_alb} MetricName=\"RequestCount\"', 'Sum', 300))" }],
            [{ id = "x5", visible = false, expression = "SEARCH('${local.obs_alb} MetricName=\"HTTPCode_ELB_5XX_Count\" OR MetricName=\"HTTPCode_Target_5XX_Count\"', 'Sum', 300)" }],
            [{ id = "ok", label = "성공률 %", expression = "IF(r > 0, 100 * (1 - FILL(SUM(x5), 0) / r))" }],
          ]
          annotations = { horizontal = [{ label = "목표 99%", value = 99 }] }
        }
      }),
      merge(local.obs_graph, {
        x     = 0
        y     = 8
        width = 12
        properties = {
          title  = "대상 응답 시간 (초)"
          region = var.region
          view   = "timeSeries"
          stat   = "Average"
          period = 300
          metrics = [
            [{ id = "p95", label = "p95", expression = "MAX(SEARCH('${local.obs_alb} MetricName=\"TargetResponseTime\"', 'p95', 300))" }],
            [{ id = "mx", label = "최대", expression = "MAX(SEARCH('${local.obs_alb} MetricName=\"TargetResponseTime\"', 'Maximum', 300))" }],
          ]
          annotations = { horizontal = [{ label = "경보 기준 2초(최대, 15분 연속)", value = 2 }] }
        }
      }),
      merge(local.obs_graph, {
        x     = 12
        y     = 8
        width = 12
        properties = {
          title  = "대상 그룹별 정상 · 비정상 대상 수 (앱마다 하나)"
          region = var.region
          view   = "timeSeries"
          stat   = "Minimum"
          period = 60
          metrics = [
            [{ id = "hh", label = "정상", expression = "SEARCH('${local.obs_alb_tg} MetricName=\"HealthyHostCount\"', 'Minimum', 60)" }],
            [{ id = "uh", label = "비정상", expression = "SEARCH('${local.obs_alb_tg} MetricName=\"UnHealthyHostCount\"', 'Maximum', 60)" }],
          ]
        }
      }),

      # ── 클러스터(Container Insights)
      merge(local.obs_graph, {
        x     = 0
        y     = 14
        width = 8
        properties = {
          title  = "노드 CPU · 메모리 사용률 % (클러스터 평균)"
          region = var.region
          view   = "timeSeries"
          stat   = "Average"
          period = 300
          metrics = [
            ["ContainerInsights", "node_cpu_utilization", "ClusterName", local.obs_cluster, { label = "CPU" }],
            ["ContainerInsights", "node_memory_utilization", "ClusterName", local.obs_cluster, { label = "메모리" }],
          ]
        }
      }),
      merge(local.obs_graph, {
        x     = 8
        y     = 14
        width = 8
        properties = {
          title  = "네임스페이스별 파드 CPU 사용률 %"
          region = var.region
          view   = "timeSeries"
          stat   = "Average"
          period = 300
          metrics = [
            [{ id = "pc", expression = "SEARCH('${local.obs_ci_ns} MetricName=\"pod_cpu_utilization\" ClusterName=\"${local.obs_cluster}\"', 'Average', 300)" }],
          ]
        }
      }),
      merge(local.obs_graph, {
        x     = 16
        y     = 14
        width = 8
        properties = {
          title  = "네임스페이스별 파드 메모리 사용률 %"
          region = var.region
          view   = "timeSeries"
          stat   = "Average"
          period = 300
          metrics = [
            [{ id = "pm", expression = "SEARCH('${local.obs_ci_ns} MetricName=\"pod_memory_utilization\" ClusterName=\"${local.obs_cluster}\"', 'Average', 300)" }],
          ]
        }
      }),
      merge(local.obs_graph, {
        x     = 0
        y     = 20
        width = 24
        properties = {
          title  = "파드별 컨테이너 재시작 수 (0 이 아니면 그 파드 로그를 본다 — 저장 쿼리 「앱 오류 줄」)"
          region = var.region
          view   = "timeSeries"
          stat   = "Maximum"
          period = 300
          metrics = [
            [{ id = "rs", expression = "SEARCH('${local.obs_ci_pod} MetricName=\"pod_number_of_container_restarts\" ClusterName=\"${local.obs_cluster}\"', 'Maximum', 300)" }],
          ]
        }
      }),

      # ── DB(RDS)
      merge(local.obs_graph, {
        x     = 0
        y     = 26
        width = 8
        properties = {
          title   = "RDS CPU 사용률 % (경보 80%)"
          region  = var.region
          view    = "timeSeries"
          stat    = "Average"
          period  = 300
          metrics = [for db in local.obs_databases : ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", db]]
        }
      }),
      merge(local.obs_graph, {
        x     = 8
        y     = 26
        width = 8
        properties = {
          title   = "RDS 연결 수"
          region  = var.region
          view    = "timeSeries"
          stat    = "Maximum"
          period  = 300
          metrics = [for db in local.obs_databases : ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", db]]
        }
      }),
      merge(local.obs_graph, {
        x     = 16
        y     = 26
        width = 8
        properties = {
          title   = "RDS 남은 저장 공간 (바이트, 경보 2 GiB)"
          region  = var.region
          view    = "timeSeries"
          stat    = "Minimum"
          period  = 300
          metrics = [for db in local.obs_databases : ["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", db]]
        }
      }),
    ]
  })
}

# ── Logs Insights 저장 쿼리
# 이름의 「aws-lab/」은 콘솔에서 폴더로 보인다. 쿼리 문법은 2026-12-09 실제 로그 그룹에 돌려 확인했다(최근 6시간: NetBox 401 · 403 이 잡힘).

resource "aws_cloudwatch_query_definition" "app_http_errors" {
  name            = "aws-lab/앱 HTTP 4xx · 5xx (NetBox · GLPI 접근 로그)"
  log_group_names = [aws_cloudwatch_log_group.container_insights["application"].name]

  query_string = <<-EOT
    # 상태 코드별 건수(5분 단위). 5xx 가 보이면 아래 「앱 5xx 줄」로 실제 요청을 본다. ELB-HealthChecker 는 ALB 상태 검사.
    filter kubernetes.namespace_name in ["netbox", "glpi"]
    | parse log /" (?<status>[1-5]\d\d) /
    | filter status like /^[45]/
    | stats count(*) as n by kubernetes.namespace_name as app, status, bin(5m) as t
    | sort t desc, n desc
  EOT
}

resource "aws_cloudwatch_query_definition" "app_5xx_lines" {
  name            = "aws-lab/앱 5xx 줄 (최근 100)"
  log_group_names = [aws_cloudwatch_log_group.container_insights["application"].name]

  query_string = <<-EOT
    # 앱이 5xx 를 돌려준 요청 줄. 경보 aws-lab-alb-target-5xx 가 울리면 먼저 본다.
    filter kubernetes.namespace_name in ["netbox", "glpi"]
    | parse log /" (?<status>[1-5]\d\d) /
    | filter status like /^5/
    | fields @timestamp, kubernetes.namespace_name as app, kubernetes.pod_name as pod, log
    | sort @timestamp desc
    | limit 100
  EOT
}

resource "aws_cloudwatch_query_definition" "app_errors" {
  name            = "aws-lab/앱 오류 줄 (네임스페이스별)"
  log_group_names = [aws_cloudwatch_log_group.container_insights["application"].name]

  query_string = <<-EOT
    # 오류 · 예외 줄 수. 특정 파드를 보려면 마지막 두 줄을 「| fields @timestamp, kubernetes.pod_name, log | sort @timestamp desc | limit 100」으로 바꾼다.
    filter log like /(?i)(error|exception|traceback|fatal|panic)/
    | stats count(*) as n by kubernetes.namespace_name as ns, kubernetes.container_name as container
    | sort n desc
  EOT
}

resource "aws_cloudwatch_query_definition" "netpol_deny" {
  name = "aws-lab/NetworkPolicy 거부 판정 (판정 기록 켠 날만)"

  query_string = <<-EOT
    # 로그 그룹 /aws/eks/aws-lab-dev/cluster 를 골라 실행한다(20-cluster 가 만들고 매일 지움 — 그래서 쿼리에 묶지 않음).
    # 판정 기록 스위치(#102, 20-cluster var.enable_policy_event_logs)를 켠 날에만 결과가 나온다. 컨트롤 플레인 감사 로그는 뺀다.
    filter @logStream not like /^kube-apiserver/ and @message like /DENY/
    | fields @timestamp, @logStream, @message
    | sort @timestamp desc
    | limit 200
  EOT
}
