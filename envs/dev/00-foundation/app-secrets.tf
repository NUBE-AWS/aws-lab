# 업무 앱의 빈 비밀(설계 4.4 · 10장 카드 「앱별 빈 비밀」, #80). NetBox 2개 + GLPI 3개(#148 · #222) + n8n 5개(#167 · #254).
#
# - Terraform 은 이름 · 설명(자리)만 만들고 값(버전)은 만들지 않는다. ecr.tf 의 ghcr 비밀과 같은 형식.
#   값을 Terraform 으로 넣으면 상태 파일에 평문으로 남고, 값을 읽는 자원을 두면 PR plan 이 GetSecretValue 거부(#40)로 실패한다.
# - 이름 형식 aws-lab/<네임스페이스>/<앱>/<용도>(온프레미스 Vault secret/<ns>/<앱> 대응).
#   External Secrets 는 aws-lab/* 를 읽고, db-account Job 은 aws-lab/*/*/db 에만 값을 넣는다(20-cluster pod-identity.tf, #81).
# - 00-foundation(상시)에 두는 이유: 지운 비밀은 삭제 대기(기본 30일) 동안 같은 이름으로 다시 만들 수 없어
#   매일 지우는 스택에 두면 다음 날 생성이 실패한다. 값도 매일 유지되어야 한다(secret-key 가 바뀌면 세션이 끊기고,
#   db 는 스냅샷에서 복원한 DB 의 비밀번호와 맞아야 한다).
# - 삭제 대기(recovery_window_in_days)는 기본 30일(#80 결정) — 실수로 지운 비밀을 되살릴 여유.
# - 값 넣기: secret-key · glpi admin · n8n encryption-key · owner · anthropic-api-key 는 사람이 한 번(docs/operations.md 「앱 비밀 값 넣기」),
#   db 는 db-account Job(gitops 단계).
# - 비용: 비밀 하나 월 0.40달러 → 10개 월 4.00달러(만드는 순간부터).
# - GLPI(#148)
#   - db: db-account Job 역할의 권한(rds!db-* 읽기 · aws-lab/*/*/db-?????? 쓰기)이 이미 이 이름과 MariaDB 마스터 비밀을
#     덮으므로 20-cluster 는 바꾸지 않는다.
#   - admin: GLPI 는 새로 설치할 때마다 알려진 비밀번호의 기본 계정 4개(glpi · tech · normal · post-only)를 만들고, 우리는
#     매일 새로 설치한다. 기동 뒤 glpi 비밀번호를 이 값으로 바꾸고 나머지를 끈다(gitops 쪽). External Secrets 의 읽기 범위
#     aws-lab/* 가 덮는다. db-account Job 의 쓰기 범위(…/db-??????)에는 들지 않아 Job 이 이 값을 덮어쓸 수 없다.
#   - agent(#222): GLPI Agent 가 인벤토리를 보낼 때 쓰는 Basic 인증 JSON {"login","password"}. GLPI 는 매일 새로 설치되므로
#     기동 때 이 값으로 인벤토리를 켜고 인증을 설정한다(gitops 쪽). 비어 있으면 인벤토리를 켜지 않을 뿐 GLPI 는 기동한다.
#     같은 값을 PC 의 GLPI Agent 설정에 넣는다. Job 의 쓰기 범위(…/db-??????) 밖이라 Job 이 덮어쓸 수 없다.
# - n8n(#167) — DB 는 NetBox 와 같은 RDS PostgreSQL(앱별 계정). 20-cluster 는 바꾸지 않는다(위 GLPI 와 같은 이유).
#   - db: db-account Job 이 넣는다(…/db-?????? 범위).
#   - encryption-key: N8N_ENCRYPTION_KEY — n8n 이 저장하는 다른 서비스 자격 증명을 암호화하는 상위 키. 무작위 값을 한 번 넣고
#     다시 넣지 않는다(바꾸면 저장된 자격 증명을 풀 수 없다). Job 의 쓰기 범위 밖이라 Job 이 덮어쓸 수 없다.
#   - owner: 소유자 계정 JSON {"email","password_hash"} — n8n 이 매일 기동 때 N8N_INSTANCE_OWNER_EMAIL ·
#     _PASSWORD_HASH 로 덮어쓴다. 평문 비밀번호는 저장하지 않고 bcrypt 해시만(n8n 형식 검사 /^\$2[aby]\$\d{2}\$…{53}$/,
#     비교 bcryptjs 2.4.3 — $2a · $2b · $2y 모두 받음, n8n@2.49.9 소스 확인). 이메일도 저장소에 적지 않는다.
#   - netbox-token(#254): n8n 이 NetBox API 를 읽을 때 쓰는 v1 토큰(40자 16진수). NetBox DB 는 매일 새로 만들어지므로
#     UP 의 NetBox 수집 단계(.github/scripts/netbox_vpc_sync.py)가 매번 읽기 전용 사용자 n8n-reader 에 이 값으로 토큰을 다시 등록하고,
#     n8n 은 기동 때 같은 값으로 자격 증명을 만든다. 값이 비어 있으면 둘 다 건너뛸 뿐 기동은 막지 않는다. Job 의 쓰기 범위 밖.
#   - anthropic-api-key: Claude API 키(Anthropic 계정 발급, #167 결정 A안). n8n 은 기동 때 자격 증명으로 가져오고(값이 없으면
#     자격 증명만 건너뜀), 경보 요약 Lambda(#173)도 이 ARN 하나만 읽을 예정. 키를 바꾸면(유출 · 교체) 두 곳 모두 다음 기동 · 호출부터
#     새 값. API 요금은 AWS 크레딧이 아니라 Anthropic 계정 청구 → Anthropic 콘솔 월 사용 한도를 함께 둔다. Job 의 쓰기 범위 밖.
#
# 암호화는 AWS 관리형 키(aws/secretsmanager) — kms_key_id 를 적지 않는다(#80 결정, 2026-11-30).
# - 고객 관리 키(CMK)는 키 요금(월 1달러)과 External Secrets · db-account 역할의 KMS 권한이 더 필요하고,
#   접근 제어는 IAM(aws-lab/* · db-?????? 범위)과 ClusterSecretStore 조건 · Kyverno(설계 4.4)가 맡아 얻는 것이 작다.
# - CMK 가 필요해지면 kms_key_id 를 더하고 #81 두 역할에 kms:Decrypt(db-account 는 GenerateDataKey 도)를 함께 더한다.

locals {
  app_secrets = {
    netbox-db = {
      name        = "aws-lab/netbox/netbox/db"
      description = "NetBox DB account password. Value is set by the platform-jobs/db-account Job, not Terraform."
    }
    netbox-secret-key = {
      name        = "aws-lab/netbox/netbox/secret-key"
      description = "NetBox (Django) SECRET_KEY. Value is set once by a person, not Terraform."
    }
    glpi-db = {
      name        = "aws-lab/glpi/glpi/db"
      description = "GLPI DB account password (MariaDB). Value is set by the platform-jobs/db-account Job, not Terraform."
    }
    glpi-admin = {
      name        = "aws-lab/glpi/glpi/admin"
      description = "GLPI built-in admin (glpi) password, applied after each fresh install. Value is set once by a person, not Terraform."
    }
    glpi-agent = {
      name        = "aws-lab/glpi/glpi/agent"
      description = "GLPI Agent inventory Basic auth as JSON {login, password}, applied on every GLPI start (#222). Value is set by a person, not Terraform."
    }
    n8n-db = {
      name        = "aws-lab/n8n/n8n/db"
      description = "n8n DB account password (PostgreSQL). Value is set by the platform-jobs/db-account Job, not Terraform."
    }
    n8n-encryption-key = {
      name        = "aws-lab/n8n/n8n/encryption-key"
      description = "n8n N8N_ENCRYPTION_KEY (encrypts stored credentials). Value is set once by a person and never rotated, not Terraform."
    }
    n8n-owner = {
      name        = "aws-lab/n8n/n8n/owner"
      description = "n8n instance owner as JSON {email, password_hash(bcrypt)}, applied on every start. Value is set by a person, not Terraform."
    }
    n8n-anthropic-api-key = {
      name        = "aws-lab/n8n/n8n/anthropic-api-key"
      description = "Anthropic (Claude) API key, read by n8n and the alert-summary Lambda. Value is set by a person, not Terraform."
    }
    n8n-netbox-token = {
      name        = "aws-lab/n8n/n8n/netbox-token"
      description = "NetBox API v1 token (40 hex chars) for the n8n read-only check, re-registered in NetBox on every UP (#254). Value is set once by a person, not Terraform."
    }
  }
}

#trivy:ignore:AWS-0098
resource "aws_secretsmanager_secret" "app" {
  for_each = local.app_secrets

  name        = each.value.name
  description = each.value.description
}
