# 10-network — 작업 뒤 삭제: VPC · 서브넷 · NAT · 엔드포인트 (설계 3.1)
# 공식 커뮤니티 모듈 terraform-aws-modules/vpc 를 쓴다(#10).

locals {
  name = "aws-lab-dev"
  azs  = ["ap-northeast-2a", "ap-northeast-2b", "ap-northeast-2c"]
}

# VPC Flow Logs 는 켜지 않는다(Trivy MEDIUM AVD-AWS-0178 예외, #22).
# - 이상 통신 탐지는 GuardDuty(설계 5.4)가 맡는다. GuardDuty 는 Flow Logs 를 켜지 않아도 AWS 내부 흐름 데이터를 따로 분석한다.
# - dev 는 작업 뒤 삭제하는 환경이라 수집 비용(GB당 약 0.25~0.50달러)을 아낀다. 통신 기록이 필요해지면 다시 검토한다.
#trivy:ignore:AVD-AWS-0178
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.9"

  name = local.name
  cidr = "10.40.0.0/16"
  azs  = local.azs

  # 서브넷 순서는 azs 순서(2a · 2b · 2c)와 같다.
  public_subnets   = ["10.40.0.0/24", "10.40.1.0/24", "10.40.2.0/24"]       # ALB, NAT
  private_subnets  = ["10.40.16.0/20", "10.40.32.0/20", "10.40.48.0/20"]    # 노드, 파드(VPC CNI)
  database_subnets = ["10.40.100.0/24", "10.40.101.0/24", "10.40.102.0/24"] # RDS

  # DB 서브넷은 전용 라우팅 테이블을 쓰고, 인터넷 · NAT 경로를 두지 않는다.
  # (끄면 DB 서브넷이 사설 라우팅 테이블을 함께 써서 NAT 경로가 생긴다)
  create_database_subnet_route_table     = true
  create_database_internet_gateway_route = false
  create_database_nat_gateway_route      = false

  # NAT 는 1개(첫 공개 서브넷 = 2a). 켜면 시간당 약 0.064달러(NAT 0.059 + 공인 IPv4 0.005)와 GB당 0.059.
  # var.enable_nat_gateway 로 켜고 끈다. 사설 라우팅 테이블 수는 NAT를 켜고 꺼도 1개로 같아 교체가 생기지 않는다.
  enable_nat_gateway = var.enable_nat_gateway
  single_nat_gateway = true

  # AWS Load Balancer Controller 와 Karpenter 가 서브넷을 찾는 태그
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
    "karpenter.sh/discovery"          = var.cluster_name
  }
}

# S3 게이트웨이 엔드포인트(무료). ECR 이미지 계층 등 S3 트래픽이 NAT 를 거치지 않는다.
# 노드 서브넷(private)의 라우팅 테이블에만 연결한다. DB 서브넷의 RDS 는 이 경로를 쓰지 않는다(설계 3.1, #43).
# 인터페이스 엔드포인트는 시간당 과금이라 두지 않는다(설계 3.1). 예외: 아래 guardduty-data(요금 없음, #231).
#
# 엔드포인트 정책(#213 Prowler 2026-12-03: 기본값 「모든 계정 · 모든 버킷」 → 좁힘). 노드 · 파드가 이 엔드포인트로 닿는 S3 를 둘로 제한한다.
# 1) ECR 이미지 계층 — ECR 문서(vpc-endpoints, 「Create the Amazon S3 gateway endpoint」)가 명시한 버킷
#    arn:aws:s3:::prod-<리전>-starport-layer-bucket/* 의 s3:GetObject. 우리 계정의 ECR(캐시)도, EKS 애드온 레지스트리도
#    계층은 이 버킷에서 받는다.
# 2) 이 계정 소유 버킷(aws:ResourceAccount) — 지금 클러스터 안에서 S3 를 쓰는 구성 요소는 없지만, 앞으로 쓸 우리 버킷은 막지 않는다.
# 이 밖의 S3(다른 계정 · 공개 버킷)는 이 엔드포인트로 거부된다 — 노드 서브넷의 S3 경로는 이 엔드포인트를 지나므로 NAT 로 돌아가지 않는다.
# 막히면: 파드 이미지 pull 실패(ImagePullBackOff, 「403 … VPC endpoint」)로 드러난다 → 필요한 버킷을 문서로 확인해 1) 에 더한다.
module "vpc_endpoints" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "~> 6.9"

  vpc_id = module.vpc.vpc_id

  endpoints = {
    s3 = {
      service         = "s3"
      service_type    = "Gateway"
      route_table_ids = module.vpc.private_route_table_ids
      policy          = data.aws_iam_policy_document.s3_endpoint.json
      tags            = { Name = "${local.name}-s3" }
    }

    # GuardDuty 런타임 모니터링(#231) — 에이전트가 런타임 이벤트를 보내는 곳. 자동 에이전트 관리를 끄고(00-foundation/guardduty.tf)
    # 이 엔드포인트를 우리가 만든다 → GuardDuty 가 Terraform 밖 엔드포인트(GuardDutyManaged)를 만들지 않아 매일 destroy 가 막히지 않는다.
    # 값은 GuardDuty 문서 「Prerequisite – Creating an Amazon VPC endpoint」 그대로:
    # - 서비스 com.amazonaws.<리전>.guardduty-data, 비공개 DNS 켬(에이전트가 guardduty-data.<리전>.amazonaws.com 으로 붙는다).
    # - 클러스터가 있는 서브넷(사설 3개), 보안 그룹은 VPC 대역에서 443(아래 security_group_rules).
    # - 엔드포인트 정책: 모두 허용 + 이 계정이 아닌 주체 거부(문서의 권장 정책).
    # - 요금: 문서 「There is no additional cost for the usage of the VPC endpoint」. Infracost 는 일반 인터페이스 엔드포인트 단가로
    #   잡을 수 있다(실제 청구 아님).
    guardduty_data = {
      service             = "guardduty-data"
      private_dns_enabled = true
      subnet_ids          = module.vpc.private_subnets
      policy              = data.aws_iam_policy_document.guardduty_endpoint.json
      tags                = { Name = "${local.name}-guardduty-data" }
    }

    # n8n → Slack 알림(#257) — n8n 이 STS(알림 역할로 바꾸기) · SNS(aws-lab-alerts 발행)를 인터넷 없이 부르는 곳.
    # - 비공개 DNS 켬: VPC 안에서 sts · sns.<리전>.amazonaws.com 이 이 엔드포인트 주소로 풀린다(n8n 설정을 바꾸지 않아도 됨).
    #   VPC 안의 다른 호출자(노드 · 다른 파드)도 이 두 서비스는 이 엔드포인트로 간다.
    # - AZ 1개(첫 사설 서브넷 = 2a)만 — 비용(2026-12-08 결정). 다른 AZ 파드는 AZ 를 건너 쓴다(AZ 간 전송 요금, 알림 몇 건이라 작음).
    #   2a 가 멈추면 VPC 안의 STS · SNS 호출이 모두 실패한다(알림 · AssumeRole). Pod Identity 자격 증명 자체는 에이전트가 주므로 영향 없음.
    # - 정책: 이 계정 주체만(guardduty_data 와 같은 문서).
    # - 요금: 인터페이스 엔드포인트 AZ 하나당 시간 요금 + GB 당 처리 요금 → 2개, 켠 시간만.
    sts = {
      service             = "sts"
      private_dns_enabled = true
      subnet_ids          = [module.vpc.private_subnets[0]]
      policy              = data.aws_iam_policy_document.guardduty_endpoint.json
      tags                = { Name = "${local.name}-sts" }
    }
    sns = {
      service             = "sns"
      private_dns_enabled = true
      subnet_ids          = [module.vpc.private_subnets[0]]
      policy              = data.aws_iam_policy_document.guardduty_endpoint.json
      tags                = { Name = "${local.name}-sns" }
    }
  }

  # 인터페이스 엔드포인트(guardduty-data · sts · sns)용 보안 그룹 — 게이트웨이 엔드포인트(s3)에는 붙지 않는다.
  create_security_group      = true
  security_group_name_prefix = "${local.name}-vpce-"
  security_group_description = "Interface VPC endpoints: HTTPS from the VPC"
  security_group_rules = {
    https_from_vpc = {
      description = "HTTPS from the VPC (nodes, pods)"
      cidr_blocks = [module.vpc.vpc_cidr_block]
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "guardduty_endpoint" {
  statement {
    sid    = "AllowAll"
    effect = "Allow"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["*"]
    resources = ["*"]
  }

  statement {
    sid    = "DenyOtherAccounts"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["*"]
    resources = ["*"]
    condition {
      test     = "StringNotEquals"
      variable = "aws:PrincipalAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

data "aws_iam_policy_document" "s3_endpoint" {
  statement {
    sid    = "EcrImageLayers"
    effect = "Allow"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["s3:GetObject"]
    resources = ["arn:aws:s3:::prod-${var.region}-starport-layer-bucket/*"]
  }

  statement {
    sid    = "ThisAccountBuckets"
    effect = "Allow"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["s3:*"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}
