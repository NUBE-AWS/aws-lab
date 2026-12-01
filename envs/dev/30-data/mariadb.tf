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

  # 로그(아래 「로그 내보내기」) — 셋 다 dynamic(재부팅 없음). description 은 바꾸면 그룹이 교체되므로 그대로 둔다.
  # log_output: 기본값 TABLE 이면 slowquery · general 이 DB 표에만 쌓여 CloudWatch 로 나가지 않는다 → FILE.
  parameter {
    name  = "log_output"
    value = "FILE"
  }
  # 느린 쿼리: 2초 넘는 것만. GLPI 두 사람 규모라 양이 적다.
  # MariaDB 11 의 이름은 log_slow_query · log_slow_query_time — 옛 이름 slow_query_log · long_query_time 은
  # RDS 파라미터 그룹에 없어 「Could not find parameter」로 실패한다(2026-12-01 PR #157 적용 실패, describe-db-parameters 로 확인).
  parameter {
    name  = "log_slow_query"
    value = "1"
  }
  parameter {
    name  = "log_slow_query_time"
    value = "2"
  }
  # general_log 는 적지 않는다(기본 꺼짐) — 모든 쿼리가 남아 양이 많다. 내보내기 목록에만 있고 쌓이는 것은 없다.
}

# 감사 로그 — MariaDB Audit Plugin(11.8 에서 지원, 2026-12-01 describe-option-group-options). 접속 · 접속 실패만(CONNECT).
# 누가 언제 접속했고 무엇이 거부됐는지 남겨 #102 「거부가 기록된 곳」의 근거로 쓴다. 쿼리 내용(QUERY)은 남기지 않는다(양 · 민감 정보).
# 옵션 설정은 모두 DYNAMIC 이고 영구(Permanent) · 지속(Persistent) 옵션이 아니라 나중에 뺄 수 있다.
resource "aws_db_option_group" "mariadb" {
  name                     = "${var.mariadb_identifier}-options"
  option_group_description = "MariaDB audit plugin: CONNECT events only (#102 deny records)"
  engine_name              = "mariadb"
  major_engine_version     = var.mariadb_major_version

  option {
    option_name = "MARIADB_AUDIT_PLUGIN"

    option_settings {
      name  = "SERVER_AUDIT_EVENTS"
      value = "CONNECT"
    }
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

# 로그 내보내기 — 4종 모두(정적 검사 권고). 실제로 쌓이는 것은 error · slowquery(2초 이상) · audit(접속만)이고,
# general 은 파라미터가 꺼져 있어 로그 그룹만 있고 비어 있다(요금은 쌓인 양만큼이라 0).
# 로그 그룹은 Terraform 이 먼저 만든다(#112 와 같은 이유: RDS 에 맡기면 무기한 보존 · destroy 뒤 남음).
locals {
  mariadb_log_exports = ["audit", "error", "general", "slowquery"]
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
  option_group_name      = aws_db_option_group.mariadb.name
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
