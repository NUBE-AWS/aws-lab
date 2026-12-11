# 관리자 권한 감시 규칙 + GuardDuty 결과 알림 → SNS aws-lab-alerts (설계 5.5 · 가이드 9.7 1단계, #44 PR 4)
#
# CloudTrail 은 기록만 한다. 이 규칙들이 「위험한 일이 일어나면 바로 메일」을 더한다. 막지는 않고 알린다.
#
# 규칙을 두는 리전이 이벤트마다 다르다.
# | 리전                         | 규칙                                              | 이유 |
# | us-east-1                    | api_rules(루트 API · IAM 자격 증명 · CI 역할 · OIDC · 관리자 그룹) | IAM 같은 전역 서비스의 API 이벤트는 us-east-1 에만 온다 |
# | us-east-1 · us-east-2 · us-west-2 · eu-north-1 · ap-southeast-2 | login_rules(모듈) | 콘솔 로그인은 주체 · 경로에 따라 이 중 한 곳에 기록된다 |
# | 서울                         | received(위 두 묶음의 패턴) · seoul_rules · GuardDuty | 넘어온 이벤트 + 서울 자체 이벤트, 알림 주제는 서울에만 |
#
# 서울 밖 규칙은 서울 기본 버스로 넘기고(전달 역할), 서울 규칙이 SNS 로 보낸다(발행 역할).
# 발행은 주제 정책에 events.amazonaws.com 을 열지 않고 규칙 대상의 실행 역할로 한다(설계 5.5).
# 역할만으로 발행되는지는 확정하지 못해(가이드 9.7) 적용 뒤 경보 시험으로 확인하고,
# 오지 않으면 주제 정책에 조건(aws:SourceArn · aws:SourceAccount)을 붙인 허용을 더한다(설계 10장).
#
# state: CloudTrail 관리 이벤트(API 호출 · 콘솔 로그인)를 받는 규칙은 ENABLED_WITH_ALL_CLOUDTRAIL_MANAGEMENT_EVENTS
# (읽기 전용 이벤트까지 받음 — 루트의 조회 호출도 알림). GuardDuty 결과는 CloudTrail 이벤트가 아니라 ENABLED.
#
# 요금: AWS 서비스 이벤트를 규칙이 받는 것은 무료. 리전 간 전달은 맞는 이벤트만 넘어가 건수가 적고,
# SNS 메일은 월 1,000건 무료 → 사실상 0.
#
# 한계(가이드 9.7):
# - 패턴 필드 이름이 틀려도 validate 는 통과하고 그 규칙은 조용히 아무것에도 맞지 않는다 → 규칙마다 한 번씩 울려 확인.
# - guardduty-disable 의 UpdateDetector 는 기능을 켜는 호출에도 맞는다. kms-key-disable 은 계정의 모든 키에 맞는다.
# - 루트가 MFA 없이 로그인하면 root-console-login · console-login-no-mfa 두 통이 온다.

locals {
  seoul_bus_arn = "arn:aws:events:${var.region}:${local.account_id}:event-bus/default"

  api_rules = {
    # 알려진 범위: us-east-1(전역 서비스)과 서울(수신 규칙)의 루트 API 호출만 본다. 루트로 다른 리전 API 를 부르면
    # 이 규칙은 알리지 않는다. 루트는 쓰지 않는 계정이고 루트 콘솔 로그인은 6개 리전에서 잡으므로 받아들인다.
    root-activity = {
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail        = { userIdentity = { type = ["Root"] } }
    }
    iam-credential-create = {
      source        = ["aws.iam"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail        = { eventName = ["CreateUser", "CreateAccessKey", "CreateLoginProfile"] }
    }
    # GitHubActionsPlan · GitHubActionsApply
    ci-role-change = {
      source        = ["aws.iam"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail = {
        eventName         = ["UpdateAssumeRolePolicy", "PutRolePolicy", "AttachRolePolicy", "DetachRolePolicy", "DeleteRolePolicy", "DeleteRole"]
        requestParameters = { roleName = [{ prefix = "GitHubActions" }] }
      }
    }
    oidc-provider-change = {
      source        = ["aws.iam"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail = {
        eventName = [
          "CreateOpenIDConnectProvider",
          "DeleteOpenIDConnectProvider",
          "UpdateOpenIDConnectProviderThumbprint",
          "AddClientIDToOpenIDConnectProvider",
          "RemoveClientIDFromOpenIDConnectProvider",
        ]
      }
    }
    # 그룹 멤버 = EKS 클러스터 관리자, 그룹 정책 = MFA 없는 호출 거부(cluster-admins.tf, 설계 4.1 · 5.5).
    # 사용자 넣기 · 정책 변경 · 삭제만. 빼기(RemoveUserFromGroup)는 권한을 줄이는 쪽이고 MFA 거부에 막혔을 때
    # 스스로 푸는 절차라 알리지 않는다(설계 5.5). AttachGroupPolicy · DetachGroupPolicy(관리형 정책 붙이기 · 떼기) · DeleteGroup(그룹째 삭제 →
    # MFA 거부도 사라짐)은 설계 문구에는 없지만 같은 결과를 내는 길이라 함께 본다.
    admin-group-change = {
      source        = ["aws.iam"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail = {
        eventName         = ["AddUserToGroup", "PutGroupPolicy", "DeleteGroupPolicy", "AttachGroupPolicy", "DetachGroupPolicy", "DeleteGroup"]
        requestParameters = { groupName = ["aws-lab-admins"] }
      }
    }
    # 계정 비밀번호 정책(password-policy.tf, #109)을 약하게 바꾸거나 지우는 것 — 권한을 얻은 공격자가 흔적을 줄이려
    # 보안 설정부터 낮추는 경로. Terraform apply 로 바뀔 때도 울린다(정상).
    password-policy-change = {
      source        = ["aws.iam"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail        = { eventName = ["UpdateAccountPasswordPolicy", "DeleteAccountPasswordPolicy"] }
    }
    # 관리 역할 전환(human-roles.tf, #82). STS 이벤트는 부른 엔드포인트의 리전에 기록된다 — CLI(서울 지역 엔드포인트)는
    # 서울, 콘솔 역할 전환은 us-east-1 일 수 있다. api_rules 는 us-east-1 규칙과 서울 수신 규칙 양쪽에 들어가 둘 다 잡는다.
    human-admin-assume = {
      source        = ["aws.sts"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail = {
        eventName         = ["AssumeRole"]
        requestParameters = { roleArn = ["arn:aws:iam::${local.account_id}:role/aws-lab-admin"] }
      }
    }
  }

  login_rules = {
    root-console-login = {
      "detail-type" = ["AWS Console Signin via CloudTrail"]
      detail        = { userIdentity = { type = ["Root"] } }
    }
    console-login-no-mfa = {
      "detail-type" = ["AWS Console Signin via CloudTrail"]
      detail        = { additionalEventData = { MFAUsed = ["No"] } }
    }
  }

  # 서울 수신 규칙: 넘어온 이벤트와 서울 자체 이벤트를 같은 패턴으로 받는다.
  # 리전 조건은 두지 않는다(넘어온 이벤트의 region 필드 값을 확인하지 못함).
  received_rules = merge(local.api_rules, local.login_rules)

  seoul_rules = {
    cloudtrail-stop-delete = {
      source        = ["aws.cloudtrail"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail        = { eventName = ["StopLogging", "DeleteTrail", "UpdateTrail", "PutEventSelectors"] }
    }
    log-bucket-policy = {
      source        = ["aws.s3"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail = {
        # 정책 + 수명 주기 · 버전 관리(설계 5.5): 보관 일수(365일)를 줄이면 추적을 건드리지 않고도 지난 기록이 지워진다.
        eventName = [
          "PutBucketPolicy",
          "DeleteBucketPolicy",
          "PutBucketLifecycle",
          "DeleteBucketLifecycle",
          "PutBucketVersioning",
        ]
        requestParameters = { bucketName = [local.cloudtrail_bucket] }
      }
    }
    guardduty-disable = {
      source        = ["aws.guardduty"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail        = { eventName = ["DeleteDetector", "UpdateDetector"] }
    }
    kms-key-disable = {
      source        = ["aws.kms"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail        = { eventName = ["ScheduleKeyDeletion", "DisableKey"] }
    }
    # 분석기를 지우거나 보관 규칙 · 결과 상태를 바꾸면 외부 접근 결과가 조용히 사라진다(access-analyzer.tf, #87).
    # 막지 않고 알린다 — CI 도 보관 규칙을 만들고 고치므로 거부(#40)하면 사람 apply 가 된다.
    access-analyzer-change = {
      source        = ["aws.access-analyzer"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail = {
        eventName = ["DeleteAnalyzer", "CreateArchiveRule", "UpdateArchiveRule", "DeleteArchiveRule", "ApplyArchiveRule", "UpdateFindings"]
      }
    }
    # EKS 접근 경로 변경(#111) — 누가 클러스터 관리자인지(액세스 항목) · 공개 엔드포인트 허용 주소와 로깅(UpdateClusterConfig) ·
    # 어느 ServiceAccount 가 어떤 IAM 역할을 받는지(Pod Identity 연결, #81 이중 잠금의 한쪽).
    # 매일 UP · DOWN 의 CI 역할과, 클러스터를 만들 때 EKS 가 스스로 부르는 서비스 연결 역할은 뺀다(2026-12-01 CloudTrail:
    # GitHubActionsApply 가 대부분, AWSServiceRoleForAmazonEKS 가 Associate/DisassociateAccessPolicy 를 부름).
    # 제외 기준은 userIdentity.arn — sessionContext.sessionIssuer.userName 으로 하면 IAM 사용자(사람 · 루트)는 그 필드가 없어
    # anything-but 에 맞지 않고 조용히 빠진다(test-event-pattern 으로 확인). 접두어 끝의 「/」로 비슷한 이름의 역할은 빠지지 않는다.
    # 남는 위험: CI 역할 자체가 탈취되면 이 규칙은 알리지 않는다 — ci-role-change · zizmor(#87) · CI 거부(#40)가 맡는다.
    eks-access-change = {
      source        = ["aws.eks"]
      "detail-type" = ["AWS API Call via CloudTrail"]
      detail = {
        eventName = [
          "CreateAccessEntry",
          "UpdateAccessEntry",
          "DeleteAccessEntry",
          "AssociateAccessPolicy",
          "DisassociateAccessPolicy",
          "UpdateClusterConfig",
          "CreatePodIdentityAssociation",
          "UpdatePodIdentityAssociation",
          "DeletePodIdentityAssociation",
        ]
        userIdentity = {
          arn = [{
            anything-but = {
              prefix = [
                "arn:aws:sts::${local.account_id}:assumed-role/GitHubActionsApply/",
                "arn:aws:sts::${local.account_id}:assumed-role/AWSServiceRoleForAmazonEKS/",
              ]
            }
          }]
        }
      }
    }
  }
}

# ── us-east-1: 전역 API 규칙 → 서울 버스 ─────────────────────────

resource "aws_cloudwatch_event_rule" "api" {
  for_each = local.api_rules
  provider = aws.us_east_1

  name          = "aws-lab-${each.key}"
  description   = "Admin-activity alert rule (global API calls, us-east-1). Forwards to the Seoul default event bus."
  state         = "ENABLED_WITH_ALL_CLOUDTRAIL_MANAGEMENT_EVENTS"
  event_pattern = jsonencode(each.value)
}

resource "aws_cloudwatch_event_target" "api_forward" {
  for_each = local.api_rules
  provider = aws.us_east_1

  rule      = aws_cloudwatch_event_rule.api[each.key].name
  target_id = "seoul-bus"
  arn       = local.seoul_bus_arn
  role_arn  = aws_iam_role.eventbridge_forward.arn
}

# ── 서울 밖 다섯 리전: 콘솔 로그인 규칙 → 서울 버스 ─────────────────

module "login_us_east_1" {
  source    = "./modules/regional-login-rules"
  providers = { aws = aws.us_east_1 }

  rules            = local.login_rules
  target_bus_arn   = local.seoul_bus_arn
  forward_role_arn = aws_iam_role.eventbridge_forward.arn
}

module "login_us_east_2" {
  source    = "./modules/regional-login-rules"
  providers = { aws = aws.us_east_2 }

  rules            = local.login_rules
  target_bus_arn   = local.seoul_bus_arn
  forward_role_arn = aws_iam_role.eventbridge_forward.arn
}

module "login_us_west_2" {
  source    = "./modules/regional-login-rules"
  providers = { aws = aws.us_west_2 }

  rules            = local.login_rules
  target_bus_arn   = local.seoul_bus_arn
  forward_role_arn = aws_iam_role.eventbridge_forward.arn
}

module "login_eu_north_1" {
  source    = "./modules/regional-login-rules"
  providers = { aws = aws.eu_north_1 }

  rules            = local.login_rules
  target_bus_arn   = local.seoul_bus_arn
  forward_role_arn = aws_iam_role.eventbridge_forward.arn
}

module "login_ap_southeast_2" {
  source    = "./modules/regional-login-rules"
  providers = { aws = aws.ap_southeast_2 }

  rules            = local.login_rules
  target_bus_arn   = local.seoul_bus_arn
  forward_role_arn = aws_iam_role.eventbridge_forward.arn
}

# ── 전달 역할: 서울 기본 버스 PutEvents 하나만 ─────────────────────
# 신뢰는 위 전달 규칙들의 ARN + 이 계정으로 제한(혼동된 대리인 방지).

data "aws_iam_policy_document" "eventbridge_forward_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values = concat(
        [for r in aws_cloudwatch_event_rule.api : r.arn],
        module.login_us_east_1.rule_arns,
        module.login_us_east_2.rule_arns,
        module.login_us_west_2.rule_arns,
        module.login_eu_north_1.rule_arns,
        module.login_ap_southeast_2.rule_arns,
        [aws_cloudwatch_event_rule.health_global.arn], # aws-events.tf(#203)
      )
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "eventbridge_forward" {
  name               = "aws-lab-eventbridge-forward"
  assume_role_policy = data.aws_iam_policy_document.eventbridge_forward_assume.json
}

data "aws_iam_policy_document" "eventbridge_forward" {
  statement {
    actions   = ["events:PutEvents"]
    resources = [local.seoul_bus_arn]
  }
}

resource "aws_iam_role_policy" "eventbridge_forward" {
  name   = "put-events-seoul-bus"
  role   = aws_iam_role.eventbridge_forward.id
  policy = data.aws_iam_policy_document.eventbridge_forward.json
}

# ── 발행 역할: 알림 주제 sns:Publish 하나만 ──────────────────────
# 신뢰는 서울의 SNS 대상 규칙 ARN + 이 계정으로 제한.

data "aws_iam_policy_document" "eventbridge_sns_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values = concat(
        [for r in aws_cloudwatch_event_rule.received : r.arn],
        [for r in aws_cloudwatch_event_rule.seoul : r.arn],
        [aws_cloudwatch_event_rule.guardduty_finding.arn],
        [aws_cloudwatch_event_rule.access_analyzer_finding.arn], # access-analyzer.tf(#87)
        [aws_cloudwatch_event_rule.ecr_scan_finding.arn],        # ecr-scan.tf(#110)
        [aws_cloudwatch_event_rule.rds_event.arn],               # aws-events.tf(#203)
        [aws_cloudwatch_event_rule.health.arn],                  # aws-events.tf(#203)
      )
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "eventbridge_sns" {
  name               = "aws-lab-eventbridge-sns"
  assume_role_policy = data.aws_iam_policy_document.eventbridge_sns_assume.json
}

data "aws_iam_policy_document" "eventbridge_sns" {
  statement {
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
  }
}

resource "aws_iam_role_policy" "eventbridge_sns" {
  name   = "publish-alerts-topic"
  role   = aws_iam_role.eventbridge_sns.id
  policy = data.aws_iam_policy_document.eventbridge_sns.json
}

# ── 서울: 수신 규칙 · 서울 규칙 → SNS ──────────────────────────────

resource "aws_cloudwatch_event_rule" "received" {
  for_each = local.received_rules

  name          = "aws-lab-${each.key}"
  description   = "Admin-activity alert rule (Seoul). Receives events forwarded from other Regions and Seoul-native events."
  state         = "ENABLED_WITH_ALL_CLOUDTRAIL_MANAGEMENT_EVENTS"
  event_pattern = jsonencode(each.value)
}

resource "aws_cloudwatch_event_target" "received" {
  for_each = local.received_rules

  rule      = aws_cloudwatch_event_rule.received[each.key].name
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.eventbridge_sns.arn
}

resource "aws_cloudwatch_event_rule" "seoul" {
  for_each = local.seoul_rules

  name          = "aws-lab-${each.key}"
  description   = "Admin-activity alert rule (Seoul Region)"
  state         = "ENABLED_WITH_ALL_CLOUDTRAIL_MANAGEMENT_EVENTS"
  event_pattern = jsonencode(each.value)
}

resource "aws_cloudwatch_event_target" "seoul" {
  for_each = local.seoul_rules

  rule      = aws_cloudwatch_event_rule.seoul[each.key].name
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.eventbridge_sns.arn
}

# ── 서울: GuardDuty 결과(심각도 4 이상 = Medium · High · Critical) → SNS (#44 문진중 님 추가 요청) ──
# 탐지기가 서울에만 있어 서울에만 둔다. 새 결과는 몇 분 안에 오고, 같은 결과의 반복 발생분은
# 탐지기의 finding_publishing_frequency(기본 SIX_HOURS) 주기로 다시 온다 — 탐지기 설정을 바꾸면
# #40 거부(UpdateDetector)에 걸려 사람 apply 가 되므로 기본값을 둔다.
resource "aws_cloudwatch_event_rule" "guardduty_finding" {
  name        = "aws-lab-guardduty-finding"
  description = "GuardDuty findings with severity 4 or higher (Medium and above)"
  state       = "ENABLED"
  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Finding"]
    detail        = { severity = [{ numeric = [">=", 4] }] }
  })
}

resource "aws_cloudwatch_event_target" "guardduty_finding" {
  rule      = aws_cloudwatch_event_rule.guardduty_finding.name
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
  role_arn  = aws_iam_role.eventbridge_sns.arn
}
