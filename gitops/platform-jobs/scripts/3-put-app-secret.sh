#!/bin/sh
# 3단계(AWS CLI 이미지): 판정이 missing 또는 rotate 일 때만 새 비밀번호를 만들어 앱 비밀에 넣는다.
# 설계 4.4 의 순서: 비밀에 먼저 넣고 → (4단계에서) DB 를 바꾼다.
# 필요한 환경 변수: APP_SECRET_ID, AWS_DEFAULT_REGION
set -eu
umask 077
state="$(cat /work/state)"
if [ "$state" = "exists" ]; then echo "step 3: nothing to do"; exit 0; fi
# 영문 · 숫자만 쓴다(16진수 48자). SQL · JSON · 접속 문자열에서 이스케이프할 문자가 없다.
od -An -N24 -tx1 /dev/urandom | tr -d ' \n' > /work/app-password
[ "$(wc -c < /work/app-password)" -eq 48 ] || { echo "password generation failed" >&2; exit 1; }
# 값은 명령줄 인자가 아니라 파일로 넘긴다(file://). 프로세스 목록과 로그에 남지 않는다.
aws secretsmanager put-secret-value --secret-id "$APP_SECRET_ID" \
  --secret-string file:///work/app-password > /dev/null
echo "step 3: new password stored in the app secret"
