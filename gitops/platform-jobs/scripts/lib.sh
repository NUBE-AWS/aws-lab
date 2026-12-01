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
