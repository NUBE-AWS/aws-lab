# IAM 계정 비밀번호 정책(#109, 설계 4.1) — 콘솔에 로그인하는 IAM 사용자(관리자 두 사람)의 비밀번호 기준.
#
# - 막는 위협: 짧거나 재사용한 비밀번호로의 무차별 대입 · 크리덴셜 스터핑. 1차 방어는 MFA(aws-lab-admins 그룹의
#   MFA 없는 호출 거부, cluster-admins.tf)이고, 이 정책은 비밀번호 쪽의 기본 위생이다. 루트 사용자에는 적용되지 않는다.
# - 만료 90일(#109 결정, 2026-12-11) — CIS · ISMS-P 점검 기준(Prowler · Trivy AWS-0062)에 맞춘다.
#   NIST SP 800-63B 는 주기적 강제 변경을 권하지 않으므로, 연장 운영 때는 MFA 를 근거로 다시 정할 수 있다.
# - hard_expiry = false — 만료돼도 잠기지 않고 다음 로그인 때 새 비밀번호를 정한다. true 면 관리자 두 사람이 모두
#   잠길 수 있고 루트로만 풀 수 있다.
# - 기존 비밀번호는 바로 무효가 되지 않고 다음 변경부터 이 기준을 따른다. 만료는 마지막 변경일부터 센다.
# - 바꾸거나 지우면 감시 규칙 password-policy-change(watch.tf)가 security 채널로 알린다.
# - 요금 없음. CI apply 로 적용된다(ci-deny.tf 거부 대상 아님).
resource "aws_iam_account_password_policy" "this" {
  minimum_password_length        = 14
  require_uppercase_characters   = true
  require_lowercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  password_reuse_prevention      = 24
  max_password_age               = 90
  hard_expiry                    = false
  allow_users_to_change_password = true
}
