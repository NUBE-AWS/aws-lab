# 워크로드 Pod Identity 역할 5개(설계 4.2 · 10장 카드 「나머지 Pod Identity 역할」, 가이드 11장 3단계, #81)
#
# - ServiceAccount 마다 역할 하나, 권한은 그 컨트롤러 · Job 이 쓰는 것만. 업무 앱 파드에는 역할을 주지 않는다
#   — 예외 하나: n8n(Slack 알림, n8n-notify.tf).
# - 신뢰 정책은 ebs-csi.tf · karpenter.tf 와 같은 세 조건(클러스터 · 네임스페이스 · ServiceAccount).
#   연결(association)은 「어느 ServiceAccount 에 줄지」, 신뢰 조건은 「정말 그 ServiceAccount 인지」를 본다 — 이중 잠금.
# - 역할 · 정책 · 연결이 같은 맵 local.workload_roles 를 돈다. 키(lbc 등)가 자원 주소라 항목을 더하거나 빼도 다른 항목은 그대로.
# - 정책은 역할의 인라인 정책(한도 10,240자) — 이 역할만 쓰고, 관리형 정책 한도(6,144자)보다 크다(#59).
# - 컨트롤러 자체(Helm 차트 · Job)는 25-addons · gitops(#76). ServiceAccount 이름이 차트의 serviceAccount.name 과
#   다르면 파드가 자격 증명을 받지 못한다 — 차트 값을 정할 때 아래 맵과 맞춘다.
# - KMS 권한 없음: 비밀은 AWS 관리형 키(#80 결정), RDS 마스터 비밀도 master_user_secret_kms_key_id 를 쓰지 않는다(30-data).
#   CMK 로 바꾸면 external-secrets · db-account 에 kms:Decrypt(db-account 는 GenerateDataKey 도)를 함께 더한다.

locals {
  partition  = data.aws_partition.current.partition
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region

  # Secrets Manager ARN 앞부분 — 계정 ID 는 조회값(코드에 적지 않음).
  secret_arn_prefix = "arn:${local.partition}:secretsmanager:${local.region}:${local.account_id}:secret:"

  workload_roles = {
    # AWS Load Balancer Controller — 공식 IAM 정책을 판 그대로(#81 결정: v3.7.0).
    # 출처: github.com/kubernetes-sigs/aws-load-balancer-controller 의 docs/install/iam_policy.json (태그 v3.7.0, 2026-11-30 받음).
    # 판을 올릴 때는 정책 파일과 #76 의 차트 판(앱 판 v3.7.0 에 해당하는 차트 판)을 같은 PR 에서 바꾼다.
    lbc = {
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
      policy_json     = file("${path.module}/policies/aws-load-balancer-controller-v3.7.0.json")
    }
    external-dns = {
      namespace       = "kube-system"
      service_account = "external-dns"
      policy_json     = data.aws_iam_policy_document.external_dns.json
    }
    external-secrets = {
      namespace       = "external-secrets"
      service_account = "external-secrets"
      policy_json     = data.aws_iam_policy_document.external_secrets.json
    }
    db-account = {
      namespace       = "platform-jobs"
      service_account = "db-account"
      policy_json     = data.aws_iam_policy_document.db_account.json
    }
    # n8n — 업무 앱 중 유일한 예외(Slack 알림). 이 역할 자체는 알림 역할로 바꾸는 것만 할 수 있다(n8n-notify.tf).
    n8n = {
      namespace       = "n8n"
      service_account = "n8n"
      policy_json     = data.aws_iam_policy_document.n8n.json
    }
  }
}

# 영역 꼭대기(aws.nube.it.kr)는 넣지 않는다(#89 리뷰) — 꼭대기의 NS · SOA 를 바꾸면 DR 영역에서 받은 위임(#131)이 깨진다.
# 꼭대기로 여는 서비스는 없다(ACM 인증서도 *.aws.nube.it.kr 하나). IAM StringLike 의 *.aws.nube.it.kr 은
# 앞에 점이 있어야 맞으므로 꼭대기는 제외되고, 소유 표시 TXT(a-<이름>.aws.nube.it.kr)는 그대로 된다.
variable "external_dns_record_names" {
  description = "Record names external-dns may change (design 3.5: only under aws.nube.it.kr, zone apex excluded). Lowercase, no trailing dot, IAM wildcard."
  type        = list(string)
  default     = ["*.aws.nube.it.kr"]
}

data "aws_iam_policy_document" "workload_trust" {
  for_each = local.workload_roles

  statement {
    sid     = "PodIdentity"
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/eks-cluster-name"
      values   = [var.cluster_name]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = [each.value.namespace]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = [each.value.service_account]
    }
  }
}

# external-dns — 영역 하나(aws.nube.it.kr, 00-foundation 출력 hosted_zone_id)만.
# 레코드 이름 조건은 변경에만 의미가 있어 변경 문장에만 둔다(Route 53 조건 키 문서, 2026-11-26 조회).
data "aws_iam_policy_document" "external_dns" {
  statement {
    sid       = "ChangeRecordsUnderAwsNubeOnly"
    effect    = "Allow"
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = ["arn:${local.partition}:route53:::hostedzone/${local.foundation.hosted_zone_id}"]

    condition {
      test     = "ForAllValues:StringLike"
      variable = "route53:ChangeResourceRecordSetsNormalizedRecordNames"
      values   = var.external_dns_record_names
    }
  }

  statement {
    sid       = "ReadOneZone"
    effect    = "Allow"
    actions   = ["route53:ListResourceRecordSets", "route53:ListTagsForResources"]
    resources = ["arn:${local.partition}:route53:::hostedzone/${local.foundation.hosted_zone_id}"]
  }

  # ListHostedZones 는 자원 단위 권한을 지원하지 않는다(API 특성) → *. 영역 목록만 보이고 레코드는 못 바꾼다.
  statement {
    sid       = "ListHostedZones"
    effect    = "Allow"
    actions   = ["route53:ListHostedZones"]
    resources = ["*"]
  }
}

# External Secrets — aws-lab/ 접두어 비밀 읽기만. 네임스페이스 격리는 IAM 이 아니라
# ClusterSecretStore 조건 + Kyverno(설계 4.4) — 그 둘이 없으면 격리가 성립하지 않는다(7.6 거부 시험).
data "aws_iam_policy_document" "external_secrets" {
  statement {
    sid       = "ReadAwsLabSecretsOnly"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = ["${local.secret_arn_prefix}aws-lab/*"]
  }
}

# DB 계정 Job — RDS 마스터 비밀 읽기 + 앱 DB 비밀에 값 넣기만. 비밀 생성 · 삭제, aws-lab/ 아래 값 읽기 권한 없음(설계 4.2).
# - rds!db-* : 이름 자체에 무작위 ID 가 들어가 미리 알 수 없다 → *.
# - aws-lab/*/*/db-?????? : Secrets Manager 가 이름 뒤에 붙이는 무작위 6글자를 한 글자씩 맞춘다 →
#   db-extra 처럼 db- 로 시작하는 다른 이름에는 맞지 않는다(Secrets Manager IAM 정책 예시, 2026-11-27 조회).
data "aws_iam_policy_document" "db_account" {
  statement {
    sid       = "ReadRdsMasterSecret"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = ["${local.secret_arn_prefix}rds!db-*"]
  }

  statement {
    sid       = "PutAppDbPasswordOnly"
    effect    = "Allow"
    actions   = ["secretsmanager:PutSecretValue"]
    resources = ["${local.secret_arn_prefix}aws-lab/*/*/db-??????"]
  }
}

resource "aws_iam_role" "workload" {
  for_each = local.workload_roles

  name               = "${var.cluster_name}-${each.key}"
  description        = "EKS Pod Identity role for ${each.value.namespace}/${each.value.service_account} only"
  assume_role_policy = data.aws_iam_policy_document.workload_trust[each.key].json
}

resource "aws_iam_role_policy" "workload" {
  for_each = local.workload_roles

  name   = "${each.key}-scoped"
  role   = aws_iam_role.workload[each.key].id
  policy = each.value.policy_json
}

# cluster_name 은 var 가 아니라 모듈 출력 — 연결이 클러스터보다 먼저 만들어지다 실패하지 않게.
resource "aws_eks_pod_identity_association" "workload" {
  for_each = local.workload_roles

  cluster_name    = module.eks.cluster_name
  namespace       = each.value.namespace
  service_account = each.value.service_account
  role_arn        = aws_iam_role.workload[each.key].arn
}
