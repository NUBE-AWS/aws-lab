# SSM 계정 기본값(서울) — 문서 공개 공유 차단(#213 Service Screener 2026-12-02, 심각도 높음)
#
# - 막는 위협: SSM 문서(Run Command · Automation 의 스크립트)를 실수로 「모든 AWS 계정」에 공유하는 것 — 문서 안의 명령 ·
#   파라미터 · 내부 주소가 공개된다. 이 계정 설정을 Disable 로 두면 공개 공유 자체가 거부된다(특정 계정 공유는 그대로 가능).
# - 확인(2026-12-02): 설정값 Enable(기본), 공유한 문서는 없음 — 끄는 데 영향 없음.
# - 리전 단위 계정 설정이다(ec2-account-defaults.tf 와 같은 성격). 이 자원을 지우면 설정이 기본값(Enable)으로 돌아간다.
resource "aws_ssm_service_setting" "documents_public_sharing" {
  setting_id    = "arn:aws:ssm:${var.region}:${local.account_id}:servicesetting/ssm/documents/console/public-sharing-permission"
  setting_value = "Disable"
}
