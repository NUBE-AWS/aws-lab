# 30-data — 작업 뒤 삭제: RDS for PostgreSQL · DB 보안 그룹 · TLS 파라미터 그룹 (설계 6.1, 가이드 12장, #65)
# 1단계: 다른 스택의 출력 읽기 · 2단계: TLS 파라미터 그룹 · 3단계: DB 보안 그룹 · 4단계: DB 인스턴스(출력은 outputs.tf).

data "aws_caller_identity" "current" {}

locals {
  # bootstrap 이 정한 상태 버킷 이름(aws-lab-tfstate-<계정 ID>). 20-cluster 와 같은 방식 — 변수 · Secret 이 필요 없다.
  state_bucket = "aws-lab-tfstate-${data.aws_caller_identity.current.account_id}"
}

# 다른 스택의 출력 읽기 — 출력 이름이 스택 사이의 계약이다.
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

# 20-cluster 에는 기대지 않는다(#151) — DB 보안 그룹의 출처를 노드 보안 그룹(20-cluster 출력)이 아니라 사설 서브넷 대역
# (10-network)으로 바꿔, 아침 켜기 · 끄기에서 30-data 를 20-cluster 와 동시에 돌린다(UP 약 10분 · DOWN 약 5분 단축).
# 그 서브넷에는 노드 · 파드(VPC CNI)만 있다. 파드 단위 구분은 NetworkPolicy · 앱별 DB 계정 · TLS 가 겹으로 맡는다(설계 5.1 · 6.1).

# 이 스택이 기대는 앞 스택 출력을 한곳에 모은다. 앞 스택의 출력 이름이 바뀌면 여기만 고친다.
locals {
  rds_kms_key_arn            = data.terraform_remote_state.foundation.outputs.rds_kms_key_arn         # 4단계: 저장 암호화(처음 만들 때만 전달, 바꿀 수 없음)
  vpc_id                     = data.terraform_remote_state.network.outputs.vpc_id                     # 3단계: DB 보안 그룹의 VPC
  database_subnet_group_name = data.terraform_remote_state.network.outputs.database_subnet_group_name # 4단계: 인터넷 경로 없는 DB 서브넷
  private_subnet_ids         = data.terraform_remote_state.network.outputs.private_subnet_ids         # 3단계: DB 를 허용할 출처(노드 · 파드 서브넷)
}

# 사설 서브넷의 대역 — 10-network 출력은 ID 뿐이라 대역을 조회한다(10-network 를 바꾸지 않으려고).
data "aws_subnet" "private" {
  for_each = toset(local.private_subnet_ids)
  id       = each.value
}

locals {
  private_subnet_cidrs = sort([for s in data.aws_subnet.private : s.cidr_block])
}

# --- 2단계: TLS 파라미터 그룹 (설계 6.1 「TLS 강제」) ---

# 주 판(17)에서 실제 판 · 파라미터 그룹 패밀리를 찾는다. 부 판은 코드에 숫자로 적지 않는다(설계 6.1).
# latest = true 가 없으면 17.x 가 여러 개 맞아 「multiple RDS engine versions」 오류가 난다(2026-11-27 시험, v6.74.0).
data "aws_rds_engine_version" "postgres" {
  engine  = "postgres"
  version = var.postgres_major_version
  latest  = true
}

resource "aws_db_parameter_group" "tls" {
  name        = "${var.identifier}-tls"
  family      = data.aws_rds_engine_version.postgres.parameter_group_family
  description = "rds.force_ssl = 1 (design 6.1: enforce TLS)"

  # PostgreSQL 15 이상은 기본값도 1 이지만, 기본값에 기대지 않고 설계의 「TLS 강제」를 코드에 남긴다.
  # 적용 방식: pending-reboot 로 적는다(#83). 값이 엔진 기본값(1)과 같아 AWS 는 이 파라미터를 Source = system,
  # ApplyMethod = pending-reboot 로 돌려준다 → immediate 로 두면 plan 마다 change 1 이 생긴다.
  # 값이 바뀌지 않으므로 재부팅이 필요 없고, TLS 강제는 그대로다(ApplyType dynamic, 2026-11-30 조회).
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }
}

# --- 3단계: DB 보안 그룹 (설계 6.1 · 5.1) ---

# 안에 ingress · egress 블록을 쓰지 않는다. 규칙은 아래 별도 자원으로 둔다.
# egress 없음: 공급자가 AWS 기본 「모두 나가기」 규칙을 지우고, DB 서브넷엔 바깥 경로도 없다. 응답은 stateful 이라 돌아간다.
# description 을 바꾸면 보안 그룹이 교체되므로 처음부터 확정한다(영어 — #18).
resource "aws_security_group" "db" {
  name        = "${var.identifier}-db"
  description = "RDS: allow 5432 only from the EKS node security group"
  vpc_id      = local.vpc_id
}

# 출처는 노드 · 파드 사설 서브넷 대역(#151 — 예전에는 노드 보안 그룹). 노드를 매일 새로 만들어 IP 가 바뀌어도 대역은 그대로다.
# 파드는 VPC CNI 로 같은 사설 서브넷의 주소를 받는다(시스템 · Karpenter 앱 노드 모두). 이 서브넷에는 노드 · 파드 말고 둔 것이 없다.
# 파드 단위 구분은 네트워크 정책(설계 5.1)과 앱별 DB 계정이 맡는다(파드별 보안 그룹은 t 계열 노드에서 못 씀).
# 보안 그룹 description 의 「node security group」 문구는 그대로 둔다 — 바꾸면 보안 그룹이 교체되고, 켜져 있는 RDS 가 붙어 있어 지울 수 없다.
resource "aws_vpc_security_group_ingress_rule" "db_from_private" {
  for_each = toset(local.private_subnet_cidrs)

  security_group_id = aws_security_group.db.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  description       = "PostgreSQL from node and pod subnets (design 6.1 and 5.1, #151)"
}

# --- 3-1단계: DB 로그 그룹 (#112) ---
# RDS 가 내보낼 로그 그룹을 Terraform 이 먼저 만든다. RDS 에 맡기면 보존 기간이 무기한이고
# destroy 뒤에도 남는다(EKS 로그와 같은 이유, 설계 3.2). 이름은 RDS 가 정한 형식 그대로여야 한다.
# - postgresql: 서버 로그 — 거부된 접속(예: TLS 없는 접속의 pg_hba 거부) · 오류가 남는다
# - upgrade:    판 올리기 기록
#
# Trivy 예외(설계상 의도):
# - AWS-0017 고객 관리 키 아님: 로그 그룹은 기본 암호화(AWS 관리)로 둔다. 고객 관리 키를 쓰려면 키 정책에
#   CloudWatch Logs 서비스 허용을 더해야 하는데, 보존 7일 · 매일 지우는 로그에 비해 범위가 크다
locals {
  rds_log_exports = ["postgresql", "upgrade"]
}

#trivy:ignore:AWS-0017
resource "aws_cloudwatch_log_group" "rds" {
  for_each = toset(local.rds_log_exports)

  name              = "/aws/rds/instance/${var.identifier}/${each.key}"
  retention_in_days = 7
}

# --- 4단계: DB 인스턴스 (설계 6.1 · 11장 「데이터」) ---
# ⚠️ 켜 두면 요금: db.t4g.small 시간당 약 0.051달러 + gp3 20GB. 매일 emergency-down 이 30 부터 지운다.
#
# Trivy 예외(설계상 의도):
# - AWS-0177 삭제 보호 꺼짐: 매일 지우는 스택(설계 6.1). 켜면 emergency-down 의 destroy 가 멈춘다
# - AWS-0176 IAM DB 인증 꺼짐: 앱 계정은 비밀번호 + Secrets Manager · External Secrets 로 준다(설계 4.4)
# - AWS-0133 Performance Insights 꺼짐: 경보는 최소로 둔다(설계 8장). 필요한 날 켤 수 있다(7일 보관은 무료)
#trivy:ignore:AWS-0177
#trivy:ignore:AWS-0176
#trivy:ignore:AWS-0133
resource "aws_db_instance" "postgres" {
  identifier = var.identifier

  # 판: 데이터 소스가 고른 「주 판의 최신」(2단계). 판은 Terraform 만 정한다 —
  # AWS 가 유지 관리 시간에 부 판을 올리면 코드의 정확한 판과 어긋나므로 자동 올리기를 끈다(#65 결정 A).
  # 매일 새로 만들어 그날의 최신 판을 받는다.
  engine                     = "postgres"
  engine_version             = data.aws_rds_engine_version.postgres.version_actual
  auto_minor_version_upgrade = false

  instance_class    = var.instance_class
  allocated_storage = var.allocated_storage
  storage_type      = "gp3"

  # 저장 암호화: RDS 전용 고객 관리 키(00-foundation, #64). 비우면 AWS 관리 키로 조용히 만들어지고
  # 만든 뒤에는 바꿀 수 없다(바꾸면 인스턴스 교체 = 데이터 소실). 원격 상태 출력이라 키가 없으면 plan 이 멈춘다.
  storage_encrypted = true
  kms_key_id        = local.rds_kms_key_arn

  # 위치 · 접근: 인터넷 경로 없는 DB 서브넷, 공개 접근 끔, 노드에서 오는 5432 만(3단계), TLS 강제(2단계).
  # Multi-AZ 는 평소 끈다(요금 2배) — 장애 조치 비교 시험(설계 9장) 때만 켠다.
  db_subnet_group_name   = local.database_subnet_group_name
  multi_az               = false
  publicly_accessible    = false
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.tls.name
  port                   = 5432

  # 새로 만들 때만 사용자 이름을 준다. 스냅샷에서 복원하면 스냅샷의 사용자를 쓰므로 null 이어야 한다.
  # 비밀번호는 RDS 가 Secrets Manager(rds!db-…)에 만들고 회전한다 — 코드 · 상태에 들어가지 않는다(설계 4.4).
  username                    = var.snapshot_identifier == null ? var.master_username : null
  manage_master_user_password = var.manage_master_user_password
  snapshot_identifier         = var.snapshot_identifier

  # 백업: 공급자 기본값은 0(백업 없음)이라 반드시 적는다. 자동 백업은 인스턴스가 있는 동안의 시점 복원 수단이다.
  backup_retention_period = 7
  copy_tags_to_snapshot   = true

  # 삭제: 매일 지우는 스택. skip_final_snapshot 기본값 false 면 destroy 가 최종 스냅샷 이름을 요구하며 실패한다.
  # 자동 백업을 남기지 않는 것도 기본값에 기대지 않고 적는다(남으면 삭제 뒤에도 저장 요금). 남길 데이터는 지우기 전 수동 스냅샷.
  deletion_protection      = false
  skip_final_snapshot      = true
  delete_automated_backups = true

  # 로그 내보내기(#112): 로그 그룹이 먼저 있어야 한다 — 순서가 바뀌면 RDS 가 무기한 보존 그룹을 먼저 만들고
  # Terraform 은 「이미 있음」으로 실패한다. destroy 때는 반대로 인스턴스가 먼저 지워진다.
  enabled_cloudwatch_logs_exports = local.rds_log_exports
  depends_on                      = [aws_cloudwatch_log_group.rds]
}
