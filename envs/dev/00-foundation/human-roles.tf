# 사람의 역할 둘 — 읽기(aws-lab-view) · 관리(aws-lab-admin) (#82, 설계 4.1)
#
# 사람은 IAM 사용자로 로그인한 뒤(콘솔 MFA · aws login) 일에 맞는 역할로 전환한다.
# - 평소 조회 · plan 은 읽기 역할, apply · 콘솔 변경은 관리 역할. 관리 역할 세션은 1시간이라 쓰고 나면 저절로 끝난다.
# - 전환할 수 있는 사람은 aws-lab-admins 그룹 멤버뿐이다. 신뢰 정책은 이 계정 전체를 믿지만, 실제로 맡으려면
#   주체 쪽에도 sts:AssumeRole 허용이 있어야 한다 — 그 허용은 아래 그룹 정책 하나에만 둔다.
# - 신뢰 정책의 MFA 조건: 콘솔 · aws login 세션은 MFA 정보가 실린다(cluster-admins.tf 주석, 2026-11-27 CloudTrail 확인).
#   CI 역할(OIDC)은 MFA 정보가 없어 조건에서 거부되고, ci-deny.tf 의 명시적 거부가 한 번 더 막는다.
# - 이 PR 단계에서는 사용자의 AdministratorAccess 를 빼지 않는다. 두 사람이 전환을 확인한 뒤 각자 콘솔에서 뗀다(#82 순서 5).
# - 관리 역할로 전환하면 감시 규칙 human-admin-assume 이 메일을 보낸다(watch.tf).

data "aws_iam_policy_document" "human_role_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
    condition {
      test     = "Bool"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["true"]
    }
  }
}

resource "aws_iam_role" "human_view" {
  name                 = "aws-lab-view"
  description          = "Read-only role for team members (switch from an MFA-authenticated IAM user)"
  assume_role_policy   = data.aws_iam_policy_document.human_role_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "human_view_readonly" {
  role       = aws_iam_role.human_view.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role" "human_admin" {
  name                 = "aws-lab-admin"
  description          = "Administrator role for team members (switch from an MFA-authenticated IAM user, 1-hour session)"
  assume_role_policy   = data.aws_iam_policy_document.human_role_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "human_admin_admin" {
  role       = aws_iam_role.human_admin.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# 그룹 멤버에게 두 역할로의 전환만 허용한다. 붙이면 admin-group-change(PutGroupPolicy) 메일이 한 번 온다 — 예상된 메일.
data "aws_iam_policy_document" "cluster_admins_assume_roles" {
  statement {
    sid       = "AssumeHumanRoles"
    actions   = ["sts:AssumeRole"]
    resources = [aws_iam_role.human_view.arn, aws_iam_role.human_admin.arn]
  }
}

resource "aws_iam_group_policy" "cluster_admins_assume_roles" {
  name   = "assume-human-roles"
  group  = aws_iam_group.cluster_admins.name
  policy = data.aws_iam_policy_document.cluster_admins_assume_roles.json
}
