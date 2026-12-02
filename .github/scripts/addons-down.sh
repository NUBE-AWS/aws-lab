#!/usr/bin/env bash
# 설계 8.3 1항 — 클러스터가 만든 AWS 자원을 컨트롤러가 지우게 한 뒤에 25-addons 를 지울 수 있게 한다(#93).
#
# 순서: 루트 자동 동기화 끄기 → 하위 Application 을 단계별로 삭제(1 업무 앱 → 2 Gateway · NodePool → 3 컨트롤러).
#   - 단계는 하위 Application 의 라벨 aws-lab/down-stage("1" · "2" · "3")로 정한다(gitops 쪽 규칙, #98 · #103).
#   - 라벨이 없는 하위 Application 이 하나라도 있으면 순서를 알 수 없으므로 아무것도 지우지 않고 멈춘다.
#   - 삭제 전에 cascade finalizer(resources-finalizer.argocd.argoproj.io)를 붙인다 — Application 만 지워지고
#     그 안의 자원(Gateway → ALB, NodePool → EC2)이 남는 일을 막는다.
#   - 3단계(컨트롤러)를 지우기 전에 AWS 쪽에서 클러스터가 만든 자원(ALB · Karpenter EC2 · EBS · LBC 보안 그룹)이 0개인지 확인한다.
#     컨트롤러가 사라지면 남은 자원을 지울 주체가 없기 때문이다. 기다려도 남으면 멈춘다(사람이 설계 19.7을 본다).
# - kubectl 은 eks-temp-access.sh open 이 만든 kubeconfig 를 쓴다. 이 스크립트는 25-addons 자체는 지우지 않는다.
set -euo pipefail

: "${CLUSTER:?}"
NS=argocd
STAGE_LABEL=aws-lab/down-stage
FINALIZER=resources-finalizer.argocd.argoproj.io

summary() { echo "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
die() { echo "::error::$1"; summary "| 8.3 1항 | ❌ $1 |"; exit 1; }

# --- 1) 루트 자동 동기화 끄기 — 켜져 있으면 지운 하위 Application 을 루트가 다시 만든다.
if kubectl -n "$NS" get application root > /dev/null 2>&1; then
  kubectl -n "$NS" patch application root --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}' > /dev/null
  auto=$(kubectl -n "$NS" get application root -o jsonpath='{.spec.syncPolicy.automated}')
  [ -z "$auto" ] || die "루트 자동 동기화가 꺼지지 않음 — 하위 Application 을 지우지 않고 멈춤"
  echo "루트 자동 동기화 끔"
else
  echo "루트 Application 없음"
fi

# --- 2) 하위 Application 목록과 단계
apps_json=$(kubectl -n "$NS" get applications -o json)
children=$(jq -r '.items[] | select(.metadata.name != "root") | .metadata.name' <<< "$apps_json")
unlabeled=$(jq -r --arg l "$STAGE_LABEL" '.items[]
  | select(.metadata.name != "root")
  | select(((.metadata.labels // {})[$l] // "") | test("^[123]$") | not)
  | .metadata.name' <<< "$apps_json")
if [ -n "$unlabeled" ]; then
  echo "라벨 $STAGE_LABEL 가 없는 하위 Application:"; echo "$unlabeled"
  die "삭제 순서 라벨($STAGE_LABEL)이 없는 하위 Application 이 있음 — 아무것도 지우지 않고 멈춤"
fi
echo "하위 Application $(grep -c . <<< "$children" || true)개"

# 클러스터 태그가 붙은 AWS 자원 수(ALB · 실행 중 Karpenter EC2 · EBS CSI 볼륨). 이름 · ID 는 찍지 않는다.
count_leftovers() {
  local albs=0 arns arn ec2 ebs
  arns=$(aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerArn' --output text)
  for arn in $arns; do
    if aws elbv2 describe-tags --resource-arns "$arn" \
      --query "TagDescriptions[0].Tags[?Key=='elbv2.k8s.aws/cluster' && Value=='$CLUSTER'] | length(@)" \
      --output text | grep -qx '[1-9][0-9]*'; then
      albs=$((albs + 1))
    fi
  done
  # Karpenter 가 띄운 노드는 karpenter.sh/nodepool 태그를 가진다(시스템 노드 그룹 노드에는 없음). 계정에 클러스터는 하나.
  ec2=$(aws ec2 describe-instances \
    --filters "Name=tag-key,Values=karpenter.sh/nodepool" \
    "Name=instance-state-name,Values=pending,running,stopping,shutting-down" \
    --query 'length(Reservations[].Instances[])' --output text)
  ebs=$(aws ec2 describe-volumes --filters "Name=tag:ebs.csi.aws.com/cluster,Values=true" \
    --query 'length(Volumes)' --output text)
  # LBC 가 만든 보안 그룹(공유 백엔드 SG 등, 태그 elbv2.k8s.aws/cluster). 마지막 ALB 가 지워진 뒤 LBC 가 조금 늦게 지운다 —
  # 기다리지 않고 LBC(단계 3)를 지우면 주인 없이 남아 10-network 의 VPC 삭제가 DependencyViolation 으로 실패한다(2026-12-01, #154).
  sg=$(aws ec2 describe-security-groups --filters "Name=tag:elbv2.k8s.aws/cluster,Values=$CLUSTER" \
    --query 'length(SecurityGroups)' --output text)
  echo "$albs $ec2 $ebs $sg"
}

wait_no_leftovers() {
  local c
  for _ in $(seq 1 40); do
    read -r alb ec2 ebs sg <<< "$(count_leftovers)"
    c="ALB $alb · Karpenter EC2 $ec2 · EBS $ebs · LBC 보안 그룹 $sg"
    if [ "$alb" = 0 ] && [ "$ec2" = 0 ] && [ "$ebs" = 0 ] && [ "$sg" = 0 ]; then
      echo "클러스터가 만든 AWS 자원 0개($c)"
      summary "| AWS 쪽 확인 | ✅ $c |"
      return 0
    fi
    echo "남은 자원 — $c (기다림)"
    sleep 15
  done
  die "10분을 기다려도 클러스터가 만든 AWS 자원이 남음($c) — 컨트롤러를 지우지 않고 멈춤(가이드 19.7)"
}

delete_stage() {
  local stage=$1 names n
  names=$(jq -r --arg l "$STAGE_LABEL" --arg s "$stage" '.items[]
    | select(.metadata.name != "root") | select((.metadata.labels // {})[$l] == $s) | .metadata.name' <<< "$apps_json")
  if [ -z "$names" ]; then
    echo "단계 $stage: 없음"
    return 0
  fi
  for n in $names; do
    # cascade 삭제가 되도록 finalizer 를 붙인다(이미 있으면 그대로).
    if ! kubectl -n "$NS" get application "$n" -o jsonpath='{.metadata.finalizers}' | grep -q "$FINALIZER"; then
      kubectl -n "$NS" patch application "$n" --type merge -p "{\"metadata\":{\"finalizers\":[\"$FINALIZER\"]}}" > /dev/null
    fi
    kubectl -n "$NS" delete application "$n" --wait=false > /dev/null
  done
  for n in $names; do
    kubectl -n "$NS" wait --for=delete "application/$n" --timeout=900s > /dev/null 2>&1 \
      || die "단계 $stage 의 Application $n 이 15분 안에 지워지지 않음"
  done
  echo "단계 $stage: $(wc -w <<< "$names")개 삭제"
  summary "| 단계 $stage | ✅ Application $(wc -w <<< "$names")개 삭제 |"
}

delete_stage 1   # 업무 앱(EBS 볼륨 · 대상 그룹이 함께 정리됨)
delete_stage 2   # Gateway · NodePool(ALB · Karpenter EC2 가 정리됨)
wait_no_leftovers
delete_stage 3   # 컨트롤러
summary "| 8.3 1항 | ✅ 하위 Application 정리 끝 — 25-addons destroy 가능 |"
