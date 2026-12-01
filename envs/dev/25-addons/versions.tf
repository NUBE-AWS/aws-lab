terraform {
  required_version = ">= 1.10" # S3 상태 잠금(use_lockfile)을 쓰려면 1.10 이상

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    # argocd 네임스페이스의 PSA 라벨만(psa.tf, #160). 3.5.0 = 2026-11-05 배포(나온 지 2주 넘은 판), 잠금 파일에 linux · windows 체크섬.
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.5.0"
    }
  }

  # 공통 값(bucket · region · 잠금)은 ../backend.hcl 에서 받는다.
  #   terraform init -backend-config=../backend.hcl
  # key 는 이 스택의 상태 파일 위치 — emergency-down 이 이 key 로 자원이 남았는지 본다(#77).
  backend "s3" {
    key = "dev/addons/terraform.tfstate"
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = merge(var.tags, { Stack = "25-addons" })
  }
}

# 엔드포인트 · CA 는 원격 상태가 아니라 클러스터 이름으로 AWS 에서 다시 읽는다.
data "aws_eks_cluster" "this" {
  name = local.cluster_name
}

# 토큰은 exec(aws eks get-token)로 받는다 — data "aws_eks_cluster_auth" 로 읽으면 토큰이 상태 파일에 남는다(가이드 13.4).
# 접속하는 주체는 apply 하는 쪽의 IAM 신원(액세스 항목)이 권한을 정한다. 지금은 사람(aws-lab-admins)이 적용한다(설계 7.4).
# #93 이후(개발 환경 한정): CI 적용 역할도 같은 exec 로 접속한다 — 실행 중에만 러너 IP /32 와 임시 액세스 항목이 생긴다.
provider "helm" {
  kubernetes = {
    host                   = data.aws_eks_cluster.this.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", local.cluster_name, "--region", var.region]
    }
  }
}

# helm 공급자와 같은 접속 방식(exec 토큰 — 상태에 남지 않음, 접속 주체 = apply 하는 쪽의 신원). psa.tf 에서만 쓴다.
provider "kubernetes" {
  host                   = data.aws_eks_cluster.this.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", local.cluster_name, "--region", var.region]
  }
}
