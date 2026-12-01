#!/bin/bash
# GLPI 시작 스크립트(#148) — 공식 entrypoint(/opt/glpi/entrypoint.sh)가 디렉터리 · DB 대기 · 설치(또는 업데이트)를 끝낸 뒤
# 이 스크립트를 실행한다(args). 기본 계정을 정리하고, 성공해야만 supervisord(Apache + cron)를 띄운다.
#
# 왜: GLPI 는 새로 설치할 때마다 알려진 비밀번호의 기본 계정 4개(glpi · tech · normal · post-only)를 활성으로 만든다.
#     이 환경은 매일 DB 를 새로 만들어 매일 새로 설치된다. 정리에 실패하면 컨테이너가 실패해 웹이 열리지 않는다.
# - glpi: 비밀번호를 Secrets Manager 의 관리자 비밀번호(aws-lab/glpi/glpi/admin)로 바꾼다. 이미 그 값이면 건너뛴다 —
#   GLPI 는 최근 쓴 비밀번호로 다시 바꾸는 것을 거부하므로 파드 재시작 때 실패하지 않게.
# - tech · normal · post-only: 끈다(user:disable). 이 명령은 결과와 상관없이 성공을 출력하므로 DB 에서 is_active 를 다시 확인한다.
# - 비밀번호는 명령줄 인자에 싣지 않는다: reset_password 는 표준 입력(두 번), 확인은 환경 변수(php getenv · MYSQL_PWD).
# - 값을 화면에 출력하지 않는다(set -x 를 켜지 않는다).
set -euo pipefail
cd /var/www/glpi

ADMIN_PW_FILE=/run/secrets/glpi/admin_password
[ -s "$ADMIN_PW_FILE" ] || { echo "[aws-lab] admin password is empty — refusing to start" >&2; exit 1; }
ADMIN_PW="$(cat "$ADMIN_PW_FILE")"
case "$ADMIN_PW" in
  " "*|*" "|*$'\t'*|*$'\n'*) echo "[aws-lab] admin password must not have leading/trailing spaces, tabs or newlines" >&2; exit 1 ;;
esac
[ "${#ADMIN_PW}" -ge 16 ] || { echo "[aws-lab] admin password must be at least 16 characters" >&2; exit 1; }

# DB 질의: GLPI 와 같은 계정 · TLS(서버 인증서 · 호스트 이름 확인). 비밀번호는 MYSQL_PWD.
q() {
  MYSQL_PWD="$GLPI_DB_PASSWORD" mysql --host "$GLPI_DB_HOST" --port "$GLPI_DB_PORT" --user "$GLPI_DB_USER" \
    --ssl --ssl-ca "$GLPI_DB_SSL_CA" --ssl-verify-server-cert \
    --batch --skip-column-names --database "$GLPI_DB_NAME" -e "$1"
}
hash_of() { q "SELECT password FROM glpi_users WHERE name = '$1'"; }
verifies() { H="$1" CHK="$2" php -r 'exit(password_verify(getenv("CHK"), getenv("H")) ? 0 : 1);'; }

# 1) glpi 비밀번호
if verifies "$(hash_of glpi)" "$ADMIN_PW"; then
  echo "[aws-lab] glpi: password already set"
else
  printf '%s\n%s\n' "$ADMIN_PW" "$ADMIN_PW" | php bin/console user:reset_password glpi
  verifies "$(hash_of glpi)" "$ADMIN_PW" || { echo "[aws-lab] glpi: password reset did not take effect" >&2; exit 1; }
  echo "[aws-lab] glpi: password set from Secrets Manager"
fi
if verifies "$(hash_of glpi)" "glpi"; then echo "[aws-lab] glpi: default password still works" >&2; exit 1; fi

# 2) 나머지 기본 계정 끄기 + 확인
for u in tech normal post-only; do
  php bin/console user:disable "$u" > /dev/null
done
active="$(q "SELECT GROUP_CONCAT(name) FROM glpi_users WHERE name IN ('tech','normal','post-only') AND is_active = 1")"
[ "$active" = "NULL" ] || [ -z "$active" ] || { echo "[aws-lab] still active: $active" >&2; exit 1; }
echo "[aws-lab] tech, normal, post-only: disabled"

# 3) 끈 계정의 기본 비밀번호도 무작위 값으로 바꾼다(한 겹 더 — #148 거부 시험 5번 선택 과제).
#    꺼진 계정은 비밀번호가 맞아도 세션이 만들어지지 않지만(Session.php), 누가 다시 켜도 기본 비밀번호로 열리지 않게.
#    기본 비밀번호가 아직 통할 때만 바꾼다(파드 재시작 때는 건너뜀). 무작위 값은 저장하지 않는다 — 이 계정들은 쓰지 않는다.
#    꺼진 계정에도 reset_password 가 동작하고 is_active 는 0 그대로임을 2026-12-01 실클러스터에서 확인.
for pair in tech:tech normal:normal post-only:postonly; do
  u="${pair%%:*}"; def="${pair#*:}"
  if verifies "$(hash_of "$u")" "$def"; then
    rnd="$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 40)"
    printf '%s\n%s\n' "$rnd" "$rnd" | php bin/console user:reset_password "$u" > /dev/null
    unset rnd
    if verifies "$(hash_of "$u")" "$def"; then echo "[aws-lab] $u: default password still works" >&2; exit 1; fi
  fi
done
echo "[aws-lab] tech, normal, post-only: default passwords replaced"

unset ADMIN_PW
exec /usr/bin/supervisord -c /etc/supervisor/supervisord.conf
