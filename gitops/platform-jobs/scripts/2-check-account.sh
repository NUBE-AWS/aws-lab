#!/bin/sh
# 2단계(psql 이미지): 앱 계정이 있는지 확인해 판정을 남긴다 — missing / exists / rotate.
# 필요한 환경 변수: DB_HOST, APP_ROLE, FORCE_ROTATE(true 면 다시 정함), PGSSLMODE, PGSSLROOTCERT. 선택: DB_PORT(5432)
set -eu
umask 077
: "${DB_PORT:=5432}" "${FORCE_ROTATE:=false}" "${PGSSLMODE:?}"
export PGSSLMODE
PGPASSWORD="$(cat /work/master-password)"; export PGPASSWORD
found="$(psql -h "$DB_HOST" -p "$DB_PORT" -U "$(cat /work/master-user)" -d postgres \
  -X -A -t -v ON_ERROR_STOP=1 -v role="$APP_ROLE" <<'SQL'
SELECT count(*) FROM pg_roles WHERE rolname = :'role';
SQL
)"
if [ "$found" = "0" ]; then state=missing
elif [ "$FORCE_ROTATE" = "true" ]; then state=rotate
else state=exists
fi
printf '%s\n' "$state" > /work/state
echo "step 2: account state = $state"
