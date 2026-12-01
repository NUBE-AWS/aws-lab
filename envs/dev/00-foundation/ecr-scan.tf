# ECR 기본 스캔(scan on push) + HIGH · CRITICAL 결과 알림 (#110, 이미지 공급망 결정은 #128)
#
# 클러스터의 이미지는 모두 pull-through 캐시(quay · ecr-public · k8s · ghcr)를 거쳐 들어온다(설계 6.4).
# 적용 전(2026-12-01): 레지스트리 스캔 설정 BASIC · 규칙 0개, 캐시 저장소 15개 모두 스캔 안 됨 → 이미지 취약점을 볼 곳이 없었다.
# Trivy(#30)는 Terraform 설정, zizmor(#87)는 워크플로만 본다.
#
# - 막는 위협: 알려진 취약점(CVE)이 있는 컨트롤러 · 앱 이미지가 조용히 쓰이는 것. 막지는 않고 알린다.
# - 기본 스캔(AWS native) 한계(문서 2026-12-01):
#   · OS 패키지만 본다 — 앱 언어 패키지(Go · Python 등)는 강화 스캔(Amazon Inspector, 유료 → 쓰지 않음)
#   · 이미지가 들어올 때 한 번 + 손 스캔. 같은 이미지는 24시간에 한 번. 뒤에 발표된 CVE 로 다시 스캔하지 않는다
#     → 보강(야간 재스캔 · CI trivy image)은 #128 C 에서 정한다
# - pull-through 캐시 저장소: 문서는 「다른 저장소와 똑같이 취급, 이미지 스캔 지원」이라고만 한다. 캐시가 원본에서 받아 오는 것을
#   scan on push 로 보는지는 명시되지 않음 → 적용 뒤 새 이미지가 캐시에 들어올 때 확인(#110).
# - 필터 「*」(WILDCARD): 모든 저장소. 규칙에 맞지 않는 저장소는 손 스캔(MANUAL)으로 남는다.
# - 요금: 기본 스캔 무료(강화 스캔 · Inspector 는 쓰지 않음). 계정 상태 변화 없음.

resource "aws_ecr_registry_scanning_configuration" "this" {
  scan_type = "BASIC"

  rule {
    scan_frequency = "SCAN_ON_PUSH"
    repository_filter {
      filter      = "*"
      filter_type = "WILDCARD"
    }
  }
}

# ── 결과 알림 → SNS aws-lab-alerts (watch.tf 의 GuardDuty 결과와 같은 방식: 규칙 대상의 실행 역할로 발행) ──
# - 스캔 완료(COMPLETE) 중 CRITICAL 또는 HIGH 가 1건 이상인 것만 — MEDIUM 이하까지 보내면 메일이 많아져 묻힌다.
# - finding-severity-counts 는 0건인 등급의 키를 아예 빼고 보낸다(문서) → 「키가 있고 > 0」 으로 맞춘다.
# - test-event-pattern 시험(2026-12-01): CRITICAL · HIGH · 둘 다 → 맞음 / MEDIUM 만 · 결과 없음 · 스캔 실패 → 안 맞음.
# - 같은 이미지의 결과는 들여올 때 한 번만 온다(재스캔 없음). 처음 적용 뒤 손 스캔을 돌리면 그만큼 메일이 온다.
resource "aws_cloudwatch_event_rule" "ecr_scan_finding" {
  name        = "aws-lab-ecr-scan-finding"
  description = "ECR basic scan completed with CRITICAL or HIGH findings"
  state       = "ENABLED"
  event_pattern = jsonencode({
    source        = ["aws.ecr"]
    "detail-type" = ["ECR Image Scan"]
    detail = {
      "scan-status" = ["COMPLETE"]
      "$or" = [
        { "finding-severity-counts" = { CRITICAL = [{ numeric = [">", 0] }] } },
        { "finding-severity-counts" = { HIGH = [{ numeric = [">", 0] }] } },
      ]
    }
  })
}

resource "aws_cloudwatch_event_target" "ecr_scan_finding" {
  rule      = aws_cloudwatch_event_rule.ecr_scan_finding.name
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.eventbridge_sns.arn
}
