# IAM 계정 비밀번호 정책(#109, 설계 4.1) — 콘솔에 로그인하는 IAM 사용자(관리자 두 사람)의 비밀번호 기준.
#
# - 막는 위협: 짧거나 재사용한 비밀번호로의 무차별 대입 · 크리덴셜 스터핑. 1차 방어는 MFA(aws-lab-admins 그룹의
#   MFA 없는 호출 거부, cluster-admins.tf)이고, 이 정책은 비밀번호 쪽의 기본 위생이다. 루트 사용자에는 적용되지 않는다.
# - 만료(max_password_age)는 두지 않는다 — NIST SP 800-63B · CIS AWS 최신판은 주기적 강제 변경을 권하지 않는다
#   (예측 가능한 약한 변경을 부름). Prowler 「90일 이내 만료」 점검 1개는 FAIL 로 남고 의도함으로 기록한다(#213).
#   Trivy AWS-0062(만료 90일 이하)도 같은 결정이라 아래 예외 주석으로 둔다.
# - 기존 비밀번호는 바로 무효가 되지 않고 다음 변경부터 이 기준을 따른다.
# - 바꾸거나 지우면 감시 규칙 password-policy-change(watch.tf)가 security 채널로 알린다.
# - 요금 없음. CI apply 로 적용된다(ci-deny.tf 거부 대상 아님).
#trivy:ignore:AWS-0062
resource "aws_iam_account_password_policy" "this" {
  minimum_password_length        = 14
  require_uppercase_characters   = true
  require_lowercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  password_reuse_prevention      = 24
  allow_users_to_change_password = true
}
