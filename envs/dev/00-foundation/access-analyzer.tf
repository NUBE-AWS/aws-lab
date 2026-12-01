# IAM Access Analyzer — 외부 접근 분석기(#87 1번, #75 추천)
#
# 자원 정책(S3 버킷 · KMS 키 · IAM 역할 신뢰 정책 · SNS · SQS · Secrets Manager · ECR 등)을 읽어
# 「이 계정 밖(다른 계정 · 익명 · 연동 자격 증명)에서 접근할 수 있는 자원」을 결과(finding)로 낸다. 막지는 않고 알린다.
#
# - 형식 ACCOUNT: 신뢰 영역 = 이 계정. ORGANIZATION 은 Organizations 가 필요해 쓰지 않는다(계정 방침).
# - 요금: 외부 접근 분석기는 무료. 미사용 접근 · 내부 접근 분석기는 유료라 만들지 않는다(2026-12-01 요금 페이지).
# - 리전: 서울 하나. IAM 역할은 전역 자원이라 서울 분석기에서도 결과가 나온다. 다른 리전의 버킷 · 키는 보지 못한다
#   — 이 계정의 자원은 서울에만 있다(CloudTrail 버킷 · 상태 버킷 · KMS 포함).
# - 처음 만들 때 서비스 연결 역할 AWSServiceRoleForAccessAnalyzer 가 자동으로 생긴다(apply 역할 AdministratorAccess).
# - 알림: 결과가 생기거나 상태가 바뀌면 EventBridge 로 온다(문서: 발생 뒤 약 1시간 안). 상태 ACTIVE 만 aws-lab-alerts 로.

resource "aws_accessanalyzer_analyzer" "external" {
  analyzer_name = "aws-lab-external-access"
  type          = "ACCOUNT"
}

# ── 보관 규칙: 의도한 외부 접근 ──────────────────────────────────
# GitHub Actions OIDC 로 맡는 역할 3개(plan · apply · nightly)는 연동 자격 증명(principal.Federated)이 맡으므로
# 「외부 접근」 결과가 된다. 신뢰 정책의 sub 조건으로 이 저장소 · 브랜치만 맡게 했다(github-oidc.tf · github-nightly.tf).
#
# 범위를 「GitHub OIDC 공급자 + 이 역할 3개」로 좁힌다:
# - 새 역할이 GitHub OIDC 를 신뢰하면(역할 이름과 무관) 보관되지 않고 알림이 온다.
# - 이 3개 역할의 신뢰 정책을 넓히는 변경(sub 조건 완화 등)은 보관 규칙이 아니라 watch.tf 의 ci-role-change 규칙이 알린다
#   (UpdateAssumeRolePolicy). sub 조건 자체는 보관 규칙 필터 키에 없다(문서 「filter keys」).
# - 보관 규칙은 만든 뒤 새로 생기는 결과에만 적용된다. 첫 적용 때 이미 생긴 결과는
#   apply-archive-rule 로 한 번 적용한다(README 「Access Analyzer」).
resource "aws_accessanalyzer_archive_rule" "github_oidc_roles" {
  analyzer_name = aws_accessanalyzer_analyzer.external.analyzer_name
  rule_name     = "github-actions-oidc-roles"

  filter {
    criteria = "principal.Federated"
    eq       = [aws_iam_openid_connect_provider.github.arn]
  }
  filter {
    criteria = "resource"
    eq = [
      aws_iam_role.github_plan.arn,
      aws_iam_role.github_apply.arn,
      aws_iam_role.github_nightly.arn,
    ]
  }
}

# ── 결과 알림 → SNS aws-lab-alerts (watch.tf 의 GuardDuty 결과와 같은 방식: 규칙 대상의 실행 역할로 발행) ──
# 상태 ACTIVE 만: 보관(ARCHIVED) · 해결(RESOLVED)로 바뀌는 이벤트는 알리지 않는다.
resource "aws_cloudwatch_event_rule" "access_analyzer_finding" {
  name        = "aws-lab-access-analyzer-finding"
  description = "IAM Access Analyzer external access findings (ACTIVE only)"
  state       = "ENABLED"
  event_pattern = jsonencode({
    source        = ["aws.access-analyzer"]
    "detail-type" = ["Access Analyzer Finding"]
    detail        = { status = ["ACTIVE"] }
  })
}

resource "aws_cloudwatch_event_target" "access_analyzer_finding" {
  rule      = aws_cloudwatch_event_rule.access_analyzer_finding.name
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.eventbridge_sns.arn
}
