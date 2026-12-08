#!/usr/bin/env bash
# UP 끝의 NetBox 수집(#254) — AWS VPC 의 대역 · 사설 IP 를 NetBox 에 넣는다.
#
# 왜 UP 때인가: RDS 는 DOWN 때 스냅샷 없이 지워져 NetBox 도 매일 빈 DB 로 시작한다. 그래서 UP 마다 다시 채운다.
# 어떻게:
#   1. 러너의 적용 역할(이미 가진 EC2 읽기 권한)로 VPC · 서브넷 · 네트워크 인터페이스(ENI)를 읽는다.
#   2. jq 로 필요한 필드만 추려 JSON 하나로 만든다.
#   3. kubectl exec 로 NetBox 파드의 Django 셸(manage.py shell)에 「데이터 + netbox_vpc_sync.py」를 표준 입력으로 넘긴다.
#      파드 안에서 ORM 으로 직접 넣으므로 NetBox API 토큰이 필요 없다.
#
# - kubectl 은 eks-temp-access.sh open 이 만든 kubeconfig(KUBECONFIG)를 쓴다.
# - 공개 저장소라 IP · ENI ID · 서브넷 ID 는 찍지 않는다. 개수만 남긴다.
set -euo pipefail

VPC_NAME=${VPC_NAME:-aws-lab-dev}   # 10-network 의 local.name
WAIT_SECONDS=${WAIT_SECONDS:-900}   # NetBox 첫 기동(빈 DB 마이그레이션)까지
HERE=$(cd "$(dirname "$0")" && pwd)

summary() { echo "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
fail() {
  summary "| NetBox 수집 | ❌ $1 |"
  echo "::error::NetBox 수집 실패 — $1"
  exit 1
}

# 1. AWS 에서 읽기
vpc_id=$(aws ec2 describe-vpcs --filters "Name=tag:Name,Values=$VPC_NAME" \
  --query 'Vpcs[0].VpcId' --output text) || fail "VPC 조회"
[ "$vpc_id" = "None" ] && fail "VPC $VPC_NAME 없음"

data=$(jq -n \
  --arg name "$VPC_NAME" \
  --argjson vpc "$(aws ec2 describe-vpcs --vpc-ids "$vpc_id" --output json)" \
  --argjson sn "$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$vpc_id" --output json)" \
  --argjson eni "$(aws ec2 describe-network-interfaces --filters "Name=vpc-id,Values=$vpc_id" --output json)" \
  '{
    vpc: {cidr: $vpc.Vpcs[0].CidrBlock, name: $name},
    subnets: [$sn.Subnets[] | {
      id: .SubnetId, cidr: .CidrBlock, az: .AvailabilityZone,
      name: ((.Tags // []) | map(select(.Key == "Name")) | .[0].Value // .SubnetId)
    }],
    ips: [$eni.NetworkInterfaces[] as $n | $n.PrivateIpAddresses[] | {
      ip: .PrivateIpAddress, primary: .Primary,
      subnet: $n.SubnetId, eni: $n.NetworkInterfaceId,
      type: $n.InterfaceType, desc: ($n.Description // ""),
      device_index: ($n.Attachment.DeviceIndex // null),
      instance: ($n.Attachment.InstanceId // null)
    }]
  }') || fail "AWS 응답 정리"

echo "AWS 에서 읽음: 서브넷 $(jq '.subnets|length' <<<"$data")개, 사설 IP $(jq '.ips|length' <<<"$data")개"

# 2. NetBox 가 준비될 때까지 기다리기(Argo CD 가 Deployment 를 만들기 전일 수 있다)
deadline=$(( $(date +%s) + WAIT_SECONDS ))
until kubectl get deploy -n netbox netbox > /dev/null 2>&1; do
  [ "$(date +%s)" -lt "$deadline" ] || fail "netbox Deployment 가 생기지 않음"
  sleep 10
done
left=$(( deadline - $(date +%s) ))
kubectl wait -n netbox --for=condition=Available deploy/netbox --timeout="${left}s" > /dev/null \
  || fail "netbox 가 Available 이 되지 않음"

# 3. n8n 읽기 토큰(#254 2단계) — External Secrets 가 만든 Secret n8n/n8n-netbox 에서 읽는다. 없으면 읽기 사용자 등록만 건너뛴다.
#    값은 로그에 찍지 않는다(::add-mask:: 로 혹시 찍혀도 가려지게).
token=$(kubectl get secret -n n8n n8n-netbox -o jsonpath='{.data.token}' 2>/dev/null | base64 -d 2>/dev/null | tr -d '[:space:]' || true)
if [ -n "$token" ]; then
  echo "::add-mask::$token"
  [[ "$token" =~ ^[0-9a-f]{40}$ ]] || fail "n8n-netbox 토큰 형식이 40자 16진수가 아님"
fi
data=$(jq --arg t "$token" '. + {reader_token: $t}' <<<"$data")

# 4. 파드 안 Django 셸에 넘기기 — 데이터는 base64 로 감싸 따옴표 · 줄바꿈 문제를 없앤다
b64=$(printf '%s' "$data" | base64 -w0)
out=$( { echo "import base64, json; DATA = json.loads(base64.b64decode('$b64'))"; cat "$HERE/netbox_vpc_sync.py"; } \
  | kubectl exec -i -n netbox deploy/netbox -c netbox -- \
      /opt/netbox/venv/bin/python /opt/netbox/netbox/manage.py shell 2>&1 ) || {
  echo "$out" | grep -v -E '([0-9]{1,3}\.){3}[0-9]{1,3}' | tail -20   # 오류 내용 — IP 가 든 줄은 빼고
  fail "NetBox 셸 실행"
}

result=$(echo "$out" | sed -n 's/^RESULT //p' | tail -1)
[ -n "$result" ] || fail "결과 줄(RESULT) 없음"
line=$(jq -r '"대역 \(.prefixes) (새 \(.prefix_created)) · IP \(.ips) (새 \(.ip_created) · 갱신 \(.ip_updated) · deprecated \(.ip_deprecated)) · n8n 읽기 토큰 \(.reader)"' <<<"$result")
kinds=$(jq -r '.kinds | to_entries | map("\(.key) \(.value)") | join(" · ")' <<<"$result")
echo "NetBox 수집 완료 — $line"
echo "종류별 — $kinds"
summary "| NetBox 수집 | ✅ $line |"
summary "| NetBox 수집(종류별) | $kinds |"
