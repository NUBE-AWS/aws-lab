#!/bin/sh
# 4단계(psql 이미지): missing 이면 계정과 DB 를 만들고, rotate 이면 비밀번호를 바꾼 뒤, 새 값으로 접속을 확인한다.
# 필요한 환경 변수: DB_HOST, APP_ROLE, APP_DB, PGSSLMODE, PGSSLROOTCERT. 선택: DB_PORT(5432)
#
# 비밀번호가 RDS 로그에 남지 않게(#113 — 오류가 난 SQL 문은 postgresql 로그에 함께 남는다):
# - 계정 생성(CREATE ROLE)에는 비밀번호를 싣지 않는다. 실패할 수 있는 문장(이미 있음 등)에 비밀번호가 없다.
# - 비밀번호는 ALTER ROLE … PASSWORD 한 문장에만 싣는다. 이 문장이 실패하면 로그에 남을 수 있다 — 남는 위험.
set -eu
umask 077
: "${DB_PORT:=5432}" "${PGSSLMODE:?}"
export PGSSLMODE
state="$(cat /work/state)"
if [ "$state" = "exists" ]; then echo "step 4: nothing to do"; exit 0; fi
PGPASSWORD="$(cat /work/master-password)"; export PGPASSWORD
# 비밀번호는 psql 안에서 파일을 읽어 변수에 담는다(\set … `cat …`). 명령줄 인자에 싣지 않는다.
psql -h "$DB_HOST" -p "$DB_PORT" -U "$(cat /work/master-user)" -d postgres \
  -X -q -v ON_ERROR_STOP=1 -v role="$APP_ROLE" -v db="$APP_DB" -v state="$state" <<'SQL'
\set pw `cat /work/app-password`
SELECT :'state' = 'missing' AS is_missing \gset
\if :is_missing
  CREATE ROLE :"role" LOGIN;
\endif
ALTER ROLE :"role" WITH LOGIN PASSWORD :'pw';
-- RDS 의 마스터 사용자는 진짜 superuser 가 아니다. PostgreSQL 16 이상에서 다른 역할을 DB 소유자로 지정하려면
-- 그 역할로 SET ROLE 할 수 있어야 하므로, 만든 역할을 자신에게 부여한다(이미 부여돼 있으면 알림만 나온다).
GRANT :"role" TO CURRENT_USER;
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'role')
 WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db') \gexec
-- 다른 앱 계정이 이 DB 에 접속하지 못하게 PUBLIC 의 CONNECT 를 뺀다(2026-12-02 n8n 거부 시험 — 같은 RDS 에서 n8n 계정이
-- netbox DB 에 접속은 됐다, 표는 권한이 없어 안 보임). PostgreSQL 은 DB 를 만들 때 PUBLIC 에 CONNECT · TEMP 를 준다.
-- - 소유 역할(APP_ROLE)은 소유자 권한으로 그대로 접속한다. 마스터 사용자는 위 GRANT 로 이 역할의 구성원이라 접속된다.
-- - 몇 번 돌려도 같은 결과(이미 빠져 있으면 아무 일 없음). 비밀번호가 없는 문장이라 실패해도 로그에 비밀이 남지 않는다.
SELECT format('REVOKE CONNECT, TEMPORARY ON DATABASE %I FROM PUBLIC', :'db') \gexec
SQL
# 새 값으로 접속 확인(설계 4.4 의 마지막 단계).
PGPASSWORD="$(cat /work/app-password)"; export PGPASSWORD
psql -h "$DB_HOST" -p "$DB_PORT" -U "$APP_ROLE" -d "$APP_DB" -X -q -A -t -v ON_ERROR_STOP=1 -c 'SELECT 1' > /dev/null
echo "step 4: account applied ($state) and login verified"
