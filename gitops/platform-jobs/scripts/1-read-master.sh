#!/bin/sh
# 1단계(AWS CLI 이미지): RDS 마스터 비밀을 읽어 메모리 볼륨에 둔다.
# 필요한 환경 변수: MASTER_SECRET_ARN, AWS_DEFAULT_REGION
set -eu
umask 077
. /scripts/lib.sh
aws secretsmanager get-secret-value --secret-id "$MASTER_SECRET_ARN" \
  --query SecretString --output text > /work/master.json
json_field username < /work/master.json > /work/master-user
json_field password < /work/master.json > /work/master-password
rm -f /work/master.json
[ -s /work/master-user ] && [ -s /work/master-password ] || { echo "master secret: username or password is empty" >&2; exit 1; }
echo "step 1: master secret read"
