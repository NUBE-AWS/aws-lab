# GuardDuty(설계 5.4, #26 결정 1) — 위협 탐지. 계정 30일 무료 뒤 사용량 과금.
#
# | 기능                                  | 상태 | 이유 |
# | 기본 탐지(CloudTrail · VPC 흐름 · DNS)  | 켬  | 탐지기를 켜면 항상 돈다. VPC Flow Logs 없이 자체 흐름을 분석 → #22 예외 근거 |
# | EKS 감사 로그(EKS_AUDIT_LOGS)          | 켬  | 에이전트 없음. 클러스터를 매일 지워 이벤트도 적다 |
# | 런타임 모니터링(RUNTIME_MONITORING)     | 켬  | #231(2026-12-03). 에이전트 관리는 수동 — 아래 「런타임 모니터링」 |
# | S3 · EBS 악성코드 · RDS 로그인 · Lambda | 끔  | #26 범위 밖(기본 탐지 + EKS 감사만 결정). 켜는 만큼 과금 → 필요하면 따로 정한다 |
#
# 런타임 모니터링(#231) — 11-26 에 끈 이유는 「자동 에이전트 관리」가 VPC 에 GuardDutyManaged 엔드포인트 · 보안 그룹을
# Terraform 밖에서 만들어 매일 하는 10-network destroy 를 막는 것이었다(#26 · #44). 그래서 자동 관리 3가지를 모두 끄고
# (추가 설정 *_MANAGEMENT = DISABLED, 적지 않으면 AWS 기본값을 따름) 필요한 것을 우리 코드가 만든다:
#   - guardduty-data 인터페이스 엔드포인트 · 보안 그룹 → 10-network(매일 같이 지워짐, 엔드포인트 요금 없음 — GuardDuty 문서)
#   - 에이전트 = EKS 애드온 aws-guardduty-agent → 20-cluster(guardduty-agent.tf, 스위치 enable_guardduty_agent)
# 요금: 런타임 모니터링은 vCPU 시간 과금. 2026-12-03 조회 무료 체험 30일(EKS_RUNTIME_MONITORING, 켜는 날부터) → 12-17 까지 0달러.
# CI 는 이 파일의 변경을 적용하지 못한다(ci-deny: UpdateDetector 거부) → 사람이 로컬에서 apply(docs/operations.md 「CI로 적용되지 않는 변경」).
#
# 기능은 하나씩 명시한다. 적지 않으면 AWS 기본값을 따라 켜질 수 있어 비용이 코드에 드러나지 않는다.
# EKS_RUNTIME_MONITORING(옛 이름)은 RUNTIME_MONITORING 과 함께 적으면 오류라 적지 않는다.

resource "aws_guardduty_detector" "main" {
  enable = true
}

locals {
  guardduty_features = {
    EKS_AUDIT_LOGS         = "ENABLED"
    RUNTIME_MONITORING     = "ENABLED"
    S3_DATA_EVENTS         = "DISABLED"
    EBS_MALWARE_PROTECTION = "DISABLED"
    RDS_LOGIN_EVENTS       = "DISABLED"
    LAMBDA_NETWORK_LOGS    = "DISABLED"
  }

  # RUNTIME_MONITORING 의 추가 설정 — 에이전트 자동 관리를 모두 끈다(위 「런타임 모니터링」).
  guardduty_runtime_additional = {
    EKS_ADDON_MANAGEMENT         = "DISABLED"
    ECS_FARGATE_AGENT_MANAGEMENT = "DISABLED"
    EC2_AGENT_MANAGEMENT         = "DISABLED"
  }
}

resource "aws_guardduty_detector_feature" "main" {
  for_each = local.guardduty_features

  detector_id = aws_guardduty_detector.main.id
  name        = each.key
  status      = each.value

  dynamic "additional_configuration" {
    for_each = each.key == "RUNTIME_MONITORING" ? local.guardduty_runtime_additional : {}
    content {
      name   = additional_configuration.key
      status = additional_configuration.value
    }
  }
}
