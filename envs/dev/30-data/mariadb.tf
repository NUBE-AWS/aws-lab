# 30-data — RDS for MariaDB 11.8: 2차 업무 앱 GLPI 의 DB (설계 6.2, #148 · #136 범위 변경)
# GLPI 는 MySQL/MariaDB 만 지원한다(PostgreSQL 불가). PostgreSQL 인스턴스(main.tf)와 같은 원칙으로 둔다:
# 매일 새로 만들고 지움 · 인터넷 경로 없는 DB 서브넷 · 공개 접근 끔 · 노드 · 파드 사설 서브넷에서만(#151) · TLS 강제 · RDS 관리 마스터 비밀 · RDS CMK.
# ⚠️ 켜 두면 요금: db.t4g.micro 시간당(서울) + gp3 20GB. 30-data 와 함께 매일 emergency-down 이 지운다.

# 주 판(11.8)에서 실제 판 · 파라미터 그룹 패밀리를 찾는다. 부 판은 코드에 숫자로 적지 않는다(PostgreSQL 과 같은 방식).
data "aws_rds_engine_version" "mariadb" {
  engine  = "mariadb"
  version = var.mariadb_major_version
  latest  = true
}

resource "aws_db_parameter_group" "mariadb" {
  name        = "${var.mariadb_identifier}-params"
  family      = data.aws_rds_engine_version.mariadb.parameter_group_family
  description = "require_secure_transport = 1 (TLS), utf8mb4 for GLPI (design 6.2)"

  # TLS 강제 — MariaDB 11.8 기본값도 1(2026-12-01 describe-engine-default-parameters)이지만 기본값에 기대지 않고 남긴다.
  # 기본값과 같은 값이라 PostgreSQL rds.force_ssl(#83)처럼 AWS 가 Source = system · pending-reboot 로 돌려줄 수 있다 →
  # immediate 로 두면 plan 마다 change 1 이 생길 수 있어 pending-reboot 로 적는다(값이 같아 재부팅 필요 없음).
  parameter {
    name         = "require_secure_transport"
    value        = "1"
    apply_method = "pending-reboot"
  }

  # 문자 집합 — 기본값이 비어 있다(엔진 기본 latin1 계열일 수 있음). GLPI 는 utf8mb4 를 요구한다.
  parameter {
    name  = "character_set_server"
    value = "utf8mb4"
  }
  parameter {
    name  = "collation_server"
    value = "utf8mb4_unicode_ci"
  }
}

# 보안 그룹 — PostgreSQL 의 db 그룹과 같은 방식(규칙은 별도 자원, egress 없음, 출처는 노드 · 파드 사설 서브넷 대역 #151).
resource "aws_security_group" "mariadb" {
  name        = "${var.mariadb_identifier}-db"
  description = "RDS MariaDB: allow 3306 only from the EKS node security group"
  vpc_id      = local.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "mariadb_from_private" {
  for_each = toset(local.private_subnet_cidrs)

  security_group_id = aws_security_group.mariadb.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 3306
  to_port           = 3306
  description       = "MariaDB from node and pod subnets (design 6.2 and 5.1, #151)"
}

# 로그 내보내기 — error 만(거부된 접속 · 오류). general · slowquery · audit 는 양이 많아 끔(비용).
# 로그 그룹은 Terraform 이 먼저 만든다(#112 와 같은 이유: RDS 에 맡기면 무기한 보존 · destroy 뒤 남음).
locals {
  mariadb_log_exports = ["error"]
}

#trivy:ignore:AWS-0017
resource "aws_cloudwatch_log_group" "mariadb" {
  for_each = toset(local.mariadb_log_exports)

  name              = "/aws/rds/instance/${var.mariadb_identifier}/${each.key}"
  retention_in_days = 7
}

# Trivy 예외(PostgreSQL 과 같은 이유):
# - AWS-0177 삭제 보호 꺼짐: 매일 지우는 스택
# - AWS-0176 IAM DB 인증 꺼짐: 앱 계정은 비밀번호 + Secrets Manager · External Secrets
# - AWS-0133 Performance Insights 꺼짐: 경보는 최소(설계 8장)
#trivy:ignore:AWS-0177
#trivy:ignore:AWS-0176
#trivy:ignore:AWS-0133
resource "aws_db_instance" "mariadb" {
  identifier = var.mariadb_identifier

  engine                     = "mariadb"
  engine_version             = data.aws_rds_engine_version.mariadb.version_actual
  auto_minor_version_upgrade = false

  instance_class    = var.mariadb_instance_class
  allocated_storage = 20
  storage_type      = "gp3"

  # 저장 암호화: PostgreSQL 과 같은 RDS 전용 고객 관리 키(00-foundation). 만든 뒤에는 바꿀 수 없다.
  storage_encrypted = true
  kms_key_id        = local.rds_kms_key_arn

  db_subnet_group_name   = local.database_subnet_group_name
  multi_az               = false
  publicly_accessible    = false
  vpc_security_group_ids = [aws_security_group.mariadb.id]
  parameter_group_name   = aws_db_parameter_group.mariadb.name
  port                   = 3306

  # 마스터 비밀번호는 RDS 가 Secrets Manager 에 만들고 회전한다(코드 · 상태에 없음, 설계 4.4).
  # 앱 계정(glpi)은 platform-jobs 의 DB 계정 Job 이 만든다(#148).
  username                    = var.mariadb_master_username
  manage_master_user_password = true

  backup_retention_period = 7
  copy_tags_to_snapshot   = true

  deletion_protection      = false
  skip_final_snapshot      = true
  delete_automated_backups = true

  enabled_cloudwatch_logs_exports = local.mariadb_log_exports
  depends_on                      = [aws_cloudwatch_log_group.mariadb]
}
