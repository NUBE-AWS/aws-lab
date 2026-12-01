#!/bin/sh
# MariaDB 2단계(MariaDB 클라이언트 이미지): 앱 계정이 있는지 확인해 판정을 남긴다 — missing / exists / rotate.
# PostgreSQL 의 2-check-account.sh 와 같은 판정 · 같은 파일(/work/state). 1 · 3단계 스크립트는 그대로 같이 쓴다.
# 필요한 환경 변수: DB_HOST, APP_USER, FORCE_ROTATE(true 면 다시 정함), SSL_CA. 선택: DB_PORT(3306)
set -eu
umask 077
. /scripts/lib.sh
: "${DB_PORT:=3306}" "${FORCE_ROTATE:=false}"
check_ident "$APP_USER"
# 마스터 비밀번호는 환경 변수 MYSQL_PWD 로 넘긴다(명령줄 인자에 싣지 않음 — 프로세스 목록에 보이지 않는다).
MYSQL_PWD="$(cat /work/master-password)"; export MYSQL_PWD
found="$(mdb --user "$(cat /work/master-user)" <<SQL
SELECT COUNT(*) FROM mysql.user WHERE User = '$APP_USER' AND Host = '%';
SQL
)"
if [ "$found" = "0" ]; then state=missing
elif [ "$FORCE_ROTATE" = "true" ]; then state=rotate
else state=exists
fi
printf '%s\n' "$state" > /work/state
echo "step 2: account state = $state"
