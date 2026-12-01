# 다른 스택의 출력 읽기 — 출력 이름이 스택 사이의 계약이다. 적용은 00 → 10 → 20 → 30 → 25(설계 7.1).

locals {
  # bootstrap 이 정한 상태 버킷 이름(aws-lab-tfstate-<계정 ID>). 계정 ID 를 코드에 적지 않으려고 조회해서 만든다.
  state_bucket = "aws-lab-tfstate-${data.aws_caller_identity.current.account_id}"
}

data "terraform_remote_state" "foundation" {
  backend = "s3"
  config = {
    bucket = local.state_bucket
    key    = "dev/foundation/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = local.state_bucket
    key    = "dev/network/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "cluster" {
  backend = "s3"
  config = {
    bucket = local.state_bucket
    key    = "dev/cluster/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = local.state_bucket
    key    = "dev/data/terraform.tfstate"
    region = var.region
  }
}

locals {
  foundation = data.terraform_remote_state.foundation.outputs

  cluster_name             = data.terraform_remote_state.cluster.outputs.cluster_name
  karpenter_queue_name     = data.terraform_remote_state.cluster.outputs.karpenter_queue_name
  karpenter_node_role_name = data.terraform_remote_state.cluster.outputs.karpenter_node_role_name
  vpc_id                   = data.terraform_remote_state.network.outputs.vpc_id
  cognito_user_pool_arn    = local.foundation.cognito_user_pool_arn
  cognito_client_id        = local.foundation.cognito_client_id
  cognito_domain           = local.foundation.cognito_domain
  db_address               = data.terraform_remote_state.data.outputs.db_address
  master_user_secret_arn   = data.terraform_remote_state.data.outputs.master_user_secret_arn
  # 2차 GLPI 의 MariaDB(#148). try 없음: 30-data 에 출력이 없으면 plan 이 멈춘다(빈 값으로 넘어가 DB 계정 Job 이 실패하는 것보다 낫다).
  mariadb_address                = data.terraform_remote_state.data.outputs.mariadb_address
  mariadb_master_user_secret_arn = data.terraform_remote_state.data.outputs.mariadb_master_user_secret_arn

  # ACM 인증서(#94) — 00-foundation 이 발급을 기다린 뒤 내는 ARN. try 없음: 출력이 없으면(발급 실패 ·
  # 00-foundation 미적용) 여기서 plan 이 멈춘다. 빈 값으로 넘어가 Gateway HTTPS 리스너가 인증서 없이 만들어지는 것보다 낫다.
  certificate_arn = local.foundation.certificate_arn
}
