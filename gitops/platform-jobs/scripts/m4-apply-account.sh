#!/bin/sh
# MariaDB 4단계(MariaDB 클라이언트 이미지): missing 이면 계정과 DB 를 만들고, rotate 이면 비밀번호를 바꾼 뒤, 새 값으로 접속을 확인한다.
# 필요한 환경 변수: DB_HOST, APP_USER, APP_DB, SSL_CA. 선택: DB_PORT(3306)
#
# PostgreSQL(4-apply-account.sh)과 같은 원칙:
# - 계정 생성(CREATE USER)에는 비밀번호를 싣지 않는다 — 잠긴 계정(ACCOUNT LOCK)으로 만들어, 비밀번호가 들어가기 전에는
#   빈 비밀번호로도 들어올 수 없다. 비밀번호는 ALTER USER 한 문장에만 싣고 그 문장에서 잠금을 푼다.
# - MariaDB 는 실패한 문장을 error 로그에 남기지 않고, 감사 로그는 접속(CONNECT)만 남긴다(PR #157) — 비밀번호가 로그에 남을 길이 없다.
# - SQL 은 표준 입력(here-doc)으로 넘긴다 — 비밀번호가 명령줄 인자에 실리지 않는다. 비밀번호는 16진수 48자라 따옴표 처리가 필요 없다.
# - REQUIRE SSL: 앱 계정도 TLS 로만 접속(서버의 require_secure_transport 와 두 겹).
set -eu
umask 077
. /scripts/lib.sh
: "${DB_PORT:=3306}"
check_ident "$APP_USER"; check_ident "$APP_DB"
state="$(cat /work/state)"
if [ "$state" = "exists" ]; then echo "step 4: nothing to do"; exit 0; fi
pw="$(cat /work/app-password)"
case "$pw" in *[!0-9a-f]*|'') echo "app password is not 48 hex chars" >&2; exit 1 ;; esac
MYSQL_PWD="$(cat /work/master-password)"; export MYSQL_PWD
if [ "$state" = "missing" ]; then
  mdb --user "$(cat /work/master-user)" <<SQL
CREATE USER IF NOT EXISTS '$APP_USER'@'%' ACCOUNT LOCK;
SQL
fi
mdb --user "$(cat /work/master-user)" <<SQL
ALTER USER '$APP_USER'@'%' IDENTIFIED BY '$pw' REQUIRE SSL ACCOUNT UNLOCK;
CREATE DATABASE IF NOT EXISTS $APP_DB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
GRANT ALL PRIVILEGES ON $APP_DB.* TO '$APP_USER'@'%';
SQL
# 새 값으로 접속 확인(설계 4.4 의 마지막 단계) — TLS(서버 인증서 · 호스트 이름 확인) 포함.
MYSQL_PWD="$pw"; export MYSQL_PWD
[ "$(mdb --user "$APP_USER" --database "$APP_DB" -e 'SELECT 1')" = "1" ] || { echo "login check failed" >&2; exit 1; }
echo "step 4: account applied ($state) and login verified"
