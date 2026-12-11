#!/usr/bin/env bash
# UP 끝의 입구 점검(#248) — 25-addons 적용 뒤, ALB 가 파드로 요청을 보낼 준비가 됐는지 본다.
#
# 무엇을 보나(모두 맞아야 통과, 기다리는 시간 안에 안 맞으면 실패 → 실패 경보 #203):
#   1. Gateway gateway/public 이 Accepted=True 이고, 붙은 라우트 수가 클러스터의 HTTPRoute 수와 같다.
#   2. TargetGroupBinding 수가 HTTPRoute 수 이상이다(라우트마다 대상 그룹 하나 이상).
#      TargetGroupBinding 은 LBC 웹훅을 거쳐 만들어진다 — 웹훅 인증서가 맞지 않으면 x509 오류로 생기지 않아 여기서 드러난다.
#      웹훅 인증서는 cert-manager 가 발급 · 주입한다(#274, gitops/root/templates/cert-manager.yaml).
#
# - kubectl 은 eks-temp-access.sh open 이 만든 kubeconfig(KUBECONFIG, 클러스터 관리자)를 쓴다.
# - 공개 저장소라 ARN · 주소는 찍지 않는다. 이름과 개수만 남긴다.
set -euo pipefail

WAIT_SECONDS=${WAIT_SECONDS:-1200} # Argo CD 동기화(wave) · cert-manager · LBC 기동 · ALB 반영까지 — 보통 5~10분

summary() { echo "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
fail() {
  summary "| 입구 점검 | ❌ $1 |"
  echo "::error::입구 점검 실패 — $1. 복구 절차는 #248 「복구」."
  exit 1
}

deadline=$(( $(date +%s) + WAIT_SECONDS ))
left() { [ "$(date +%s)" -lt "$deadline" ]; }

while :; do
  # CRD · 자원이 아직 없으면 kubectl 이 실패한다 — pipefail 로 멈추지 않게 || true(개수는 0)
  routes=$(kubectl get httproute -A --no-headers 2> /dev/null | wc -l || true)
  accepted=$(kubectl -n gateway get gateway public -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}' 2> /dev/null || true)
  attached=$(kubectl -n gateway get gateway public -o jsonpath='{.status.listeners[*].attachedRoutes}' 2> /dev/null \
    | tr ' ' '\n' | awk '{s += $1} END {print s + 0}' || true)
  tgbs=$(kubectl get targetgroupbindings -A --no-headers 2> /dev/null | wc -l || true)
  state="HTTPRoute ${routes} · Gateway Accepted=${accepted:-없음} · 붙은 라우트 ${attached} · TargetGroupBinding ${tgbs}"
  if [ "$routes" -gt 0 ] && [ "$accepted" = "True" ] && [ "$attached" -eq "$routes" ] && [ "$tgbs" -ge "$routes" ]; then
    break
  fi
  left || fail "${WAIT_SECONDS}초 안에 입구가 준비되지 않음($state)"
  echo "기다리는 중 — $state"
  sleep 20
done

summary "| 입구 점검 | ✅ $state |"
echo "입구 점검 통과 — $state"
