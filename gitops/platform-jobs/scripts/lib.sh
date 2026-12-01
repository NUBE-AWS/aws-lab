# 공통 함수. 값을 화면에 출력하지 않는다(명령 추적 출력을 켜지 않는다). POSIX sh.
#
# json_field <키> : 표준 입력의 한 줄 JSON 객체에서 문자열 값 하나를 꺼낸다.
#   RDS 관리형 마스터 비밀의 SecretString({"username":"…","password":"…"})을 읽는 용도.
#   jq 가 없는 이미지에서 쓰려고 sed 로 처리한다(aws-cli 이미지의 GNU sed).
#   값 안의 이스케이프(\" \/ \\)는 되돌린다. \uXXXX 형태는 다루지 않는다.
json_field() {
  sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\(\(\\.\|[^"\\]\)*\)".*/\1/p' \
    | sed -e 's/\\"/"/g' -e 's/\\\//\//g' -e 's/\\\\/\\/g'
}

# check_ident <값> : SQL 에 따옴표 없이 넣는 이름(계정 · DB)이 소문자 · 숫자 · _ 뿐인지 확인한다. 값은 이 저장소가 정한 상수.
check_ident() {
  case "$1" in *[!a-z0-9_]*|'') echo "invalid identifier: $1" >&2; exit 1 ;; esac
}

# mdb [mariadb 인자…] : MariaDB 클라이언트를 TLS(서버 인증서 + 호스트 이름 확인)로 부른다. 비밀번호는 MYSQL_PWD 로 받는다.
#   --ssl-verify-server-cert: 인증서 체인과 호스트 이름 확인(PostgreSQL 의 verify-full 과 같은 뜻).
#   --batch --skip-column-names: 결과 값만 출력. --connect-timeout: RDS 가 아직 준비 전이면 오래 붙잡지 않는다(Job 이 다시 시도).
mdb() {
  mariadb --host "$DB_HOST" --port "${DB_PORT:-3306}" \
    --ssl --ssl-ca "$SSL_CA" --ssl-verify-server-cert \
    --batch --skip-column-names --connect-timeout 10 "$@"
}
