#!/usr/bin/env bash
# UP 끝의 입구 점검(#248) — 25-addons 적용 뒤, ALB 가 파드로 요청을 보낼 준비가 됐는지 본다.
#
# 무엇을 보나(모두 맞아야 통과, 기다리는 시간 안에 안 맞으면 실패 → 실패 경보 #203):
#   1. LBC 웹훅 인증서 — mutating · validating 웹훅 caBundle 과 Secret kube-system/aws-load-balancer-tls 의 CA 가 같다.
#      다르면 TargetGroupBinding 생성이 x509 오류로 막혀 모든 서비스가 503 이 된다(2026-12-08).
#      Argo CD 가 Secret · 웹훅 설정을 만들고 고쳐 쓰는 수십 초 동안은 잠깐 다를 수 있으므로(2026-12-09) CA_WAIT_SECONDS 동안
#      다시 비교하고, 그래도 다르면 실패한다 — 진짜 불일치는 기다려도 풀리지 않는다.
#   2. Gateway gateway/public 이 Accepted=True 이고, 붙은 라우트 수가 클러스터의 HTTPRoute 수와 같다.
#   3. TargetGroupBinding 수가 HTTPRoute 수 이상이다(라우트마다 대상 그룹 하나 이상).
#
# - kubectl 은 eks-temp-access.sh open 이 만든 kubeconfig(KUBECONFIG)를 쓴다.
# - 공개 저장소라 ARN · 주소는 찍지 않는다. 이름과 개수만 남긴다.
# - 실패했을 때 복구 절차는 #248 「복구」(Secret · 웹훅 설정 두 개 삭제 → Argo 가 다시 만듦 → LBC 재시작).
set -euo pipefail

WAIT_SECONDS=${WAIT_SECONDS:-1200} # Argo CD 동기화(wave) · LBC 기동 · ALB 반영까지 — 보통 5~10분
CA_WAIT_SECONDS=${CA_WAIT_SECONDS:-180} # 세 자원이 생긴 뒤 CA 가 같아지기를 기다리는 시간
NS_LBC=kube-system
WEBHOOK=aws-load-balancer-webhook
SECRET=aws-load-balancer-tls

summary() { echo "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
fail() {
  summary "| 입구 점검 | ❌ $1 |"
  echo "::error::입구 점검 실패 — $1. 복구 절차는 #248 「복구」."
  exit 1
}

deadline=$(( $(date +%s) + WAIT_SECONDS ))
left() { [ "$(date +%s)" -lt "$deadline" ]; }

# 1. 웹훅 인증서 — 세 자원이 모두 생길 때까지 기다린 뒤, CA_WAIT_SECONDS 동안 같아지기를 기다린다.
ca_of() { # kind name → caBundle 들(줄마다 하나)
  kubectl get "$1" "$2" -o jsonpath='{range .webhooks[*]}{.clientConfig.caBundle}{"\n"}{end}' 2> /dev/null || true
}
read_ca() { # m(mutating) · v(validating) · s(Secret CA)를 다시 읽는다
  m=$(ca_of mutatingwebhookconfiguration "$WEBHOOK")
  v=$(ca_of validatingwebhookconfiguration "$WEBHOOK")
  s=$(kubectl -n "$NS_LBC" get secret "$SECRET" -o jsonpath='{.data.ca\.crt}' 2> /dev/null || true)
}
while :; do
  read_ca
  [ -n "$m" ] && [ -n "$v" ] && [ -n "$s" ] && break
  left || fail "LBC 웹훅 설정 · 인증서 Secret 이 ${WAIT_SECONDS}초 안에 생기지 않음"
  sleep 10
done
ca_deadline=$(( $(date +%s) + CA_WAIT_SECONDS ))
while :; do
  bad=$(printf '%s\n%s\n' "$m" "$v" | grep -v -c -x -F "$s" || true)
  [ "$bad" -eq 0 ] && break
  [ "$(date +%s)" -lt "$ca_deadline" ] \
    || fail "LBC 웹훅 caBundle ${bad}개가 인증서 Secret 의 CA 와 ${CA_WAIT_SECONDS}초 동안 다름"
  echo "웹훅 caBundle ${bad}개가 Secret CA 와 다름 — Argo CD 동기화 중일 수 있어 20초 뒤 다시 봄"
  sleep 20
  read_ca
done
echo "웹훅 인증서 일치"

# 2 · 3. Gateway 와 TargetGroupBinding — 맞을 때까지 기다린다.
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

summary "| 입구 점검 | ✅ 웹훅 인증서 일치 · $state |"
echo "입구 점검 통과 — $state"
