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

# 주인 없는 LBC 보안 그룹 정리(#259) — ALB 가 모두 지워졌는데 LBC 가 공유 백엔드 보안 그룹을 지우지 않고 넘어가는 일이 있다
# (2026-12-08, 프런트엔드 보안 그룹 삭제 재시도 뒤로 추정). LBC 가 다시 지우지 않으므로 기다려도 남는다.
# 붙은 ENI 가 없고 다른 보안 그룹 규칙이 가리키지 않는 그룹만 지운다. 하나라도 걸리면 그대로 두고 기다림을 이어 간다.
# emergency-down.yml 의 마지막 안전망(#154)과 같은 일을 컨트롤러를 지우기 전에 한다. 그룹 ID 는 찍지 않는다(개수만).
clear_orphan_lbc_sgs() {
  local sgs g eni ref_in ref_out removed=0 kept=0
  sgs=$(aws ec2 describe-security-groups --filters "Name=tag:elbv2.k8s.aws/cluster,Values=$CLUSTER" \
    --query 'SecurityGroups[].GroupId' --output text)
  for g in $sgs; do
    eni=$(aws ec2 describe-network-interfaces --filters "Name=group-id,Values=$g" \
      --query 'length(NetworkInterfaces)' --output text)
    # 이 그룹을 들어오는 · 나가는 규칙에서 가리키는 다른 보안 그룹 수. 그래도 남은 의존이 있으면 delete 가 DependencyViolation 으로 실패한다.
    ref_in=$(aws ec2 describe-security-groups --filters "Name=ip-permission.group-id,Values=$g" \
      --query "length(SecurityGroups[?GroupId!='$g'])" --output text)
    ref_out=$(aws ec2 describe-security-groups --filters "Name=egress.ip-permission.group-id,Values=$g" \
      --query "length(SecurityGroups[?GroupId!='$g'])" --output text)
    if [ "$eni" = 0 ] && [ "$ref_in" = 0 ] && [ "$ref_out" = 0 ] \
      && aws ec2 delete-security-group --group-id "$g" > /dev/null 2>&1; then
      removed=$((removed + 1))
    else
      kept=$((kept + 1))
    fi
  done
  if [ "$removed" -gt 0 ]; then
    echo "::warning::ALB 0개인데 LBC 보안 그룹이 남아 ${removed}개를 지웠습니다(#259, 붙은 ENI · 참조 규칙 없음)."
    summary "| LBC 보안 그룹 | ⚠️ 주인 없이 남은 ${removed}개 삭제(#259) |"
  fi
  [ "$kept" -eq 0 ] || echo "LBC 보안 그룹 ${kept}개는 ENI 또는 참조 규칙이 있어 지우지 않음"
}

wait_no_leftovers() {
  local c i
  for i in $(seq 1 40); do
    read -r alb ec2 ebs sg <<< "$(count_leftovers)"
    c="ALB $alb · Karpenter EC2 $ec2 · EBS $ebs · LBC 보안 그룹 $sg"
    if [ "$alb" = 0 ] && [ "$ec2" = 0 ] && [ "$ebs" = 0 ] && [ "$sg" = 0 ]; then
      echo "클러스터가 만든 AWS 자원 0개($c)"
      summary "| AWS 쪽 확인 | ✅ $c |"
      return 0
    fi
    # 보안 그룹만 남은 채 2분(8회째)이 지나면 LBC 가 지우지 않은 것으로 보고 정리한다(#259). 그 전에는 LBC 에 맡긴다.
    if [ "$i" -ge 8 ] && [ "$alb" = 0 ] && [ "$ec2" = 0 ] && [ "$ebs" = 0 ]; then
      clear_orphan_lbc_sgs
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
