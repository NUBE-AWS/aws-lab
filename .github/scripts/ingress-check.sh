#!/usr/bin/env bash
# UP 끝의 입구 점검(#248) — 25-addons 적용 뒤, ALB 가 파드로 요청을 보낼 준비가 됐는지 본다.
#
# 무엇을 보나(모두 맞아야 통과, 기다리는 시간 안에 안 맞으면 실패 → 실패 경보 #203):
#   1. LBC 웹훅 인증서 — mutating · validating 웹훅 caBundle 과 Secret kube-system/aws-load-balancer-tls 의 CA 가 같다.
#      다르면 TargetGroupBinding 생성이 x509 오류로 막혀 모든 서비스가 503 이 된다(2026-12-08).
#      다르면 웹훅 caBundle 을 Secret 의 CA 로 고친다(#274). LBC 는 Secret 의 인증서로 웹훅을 열고 있으므로 웹훅 쪽을 맞춘다.
#      차트가 렌더링마다 새 CA 를 만들고, 새 클러스터의 첫 동기화들에서 Secret 과 웹훅이 다른 렌더링에서 만들어지거나
#      확인 뒤에 웹훅만 다시 쓰일 수 있다(2026-12-11 — 일치 확인 16초 뒤 Argo CD 가 웹훅을 다시 씀). 그래서 아래 기다림
#      동안 매번 다시 비교하고, 준비가 끝난 뒤에도 SETTLE_SECONDS 동안 한 번 더 본다. 고친 값은 ignoreDifferences(#249)
#      때문에 Argo CD 가 되돌리지 않는다(2026-12-11 확인).
#   2. Gateway gateway/public 이 Accepted=True 이고, 붙은 라우트 수가 클러스터의 HTTPRoute 수와 같다.
#   3. TargetGroupBinding 수가 HTTPRoute 수 이상이다(라우트마다 대상 그룹 하나 이상).
#
# - kubectl 은 eks-temp-access.sh open 이 만든 kubeconfig(KUBECONFIG, 클러스터 관리자)를 쓴다.
# - 공개 저장소라 ARN · 주소 · 인증서 값은 찍지 않는다. 이름과 개수만 남긴다.
set -euo pipefail

WAIT_SECONDS=${WAIT_SECONDS:-1200}  # Argo CD 동기화(wave) · LBC 기동 · ALB 반영까지 — 보통 5~10분
SETTLE_SECONDS=${SETTLE_SECONDS:-90} # 준비가 끝난 뒤 웹훅이 다시 쓰이는지 지켜보는 시간
fixes=0
NS_LBC=kube-system
WEBHOOK=aws-load-balancer-webhook
SECRET=aws-load-balancer-tls

summary() { echo "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
fail() {
  summary "| 입구 점검 | ❌ $1 |"
  echo "::error::입구 점검 실패 — $1. 복구 절차는 #248 「복구」 · #274."
  exit 1
}

deadline=$(( $(date +%s) + WAIT_SECONDS ))
left() { [ "$(date +%s)" -lt "$deadline" ]; }

# 1. 웹훅 인증서 — 세 자원이 모두 생길 때까지 기다린다. 비교 · 고치기는 아래 기다림마다 한다.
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
fix_kind() { # kind — 그 웹훅 설정의 모든 웹훅 caBundle 을 Secret CA($s)로
  local n ops="" i
  n=$(kubectl get "$1" "$WEBHOOK" -o jsonpath='{range .webhooks[*]}x{end}' | wc -c)
  for ((i = 0; i < n; i++)); do
    ops+="{\"op\":\"replace\",\"path\":\"/webhooks/$i/clientConfig/caBundle\",\"value\":\"$s\"},"
  done
  kubectl patch "$1" "$WEBHOOK" --type=json -p "[${ops%,}]" > /dev/null
}
ensure_ca() { # 다르면 고치고 횟수를 센다. 고친 뒤에도 다르면 실패한다.
  read_ca
  bad=$(printf '%s\n%s\n' "$m" "$v" | grep -v -c -x -F "$s" || true)
  [ "$bad" -eq 0 ] && return 0
  echo "웹훅 caBundle ${bad}개가 인증서 Secret 의 CA 와 다름 — Secret 의 CA 로 고침(#274)"
  fix_kind mutatingwebhookconfiguration
  fix_kind validatingwebhookconfiguration
  fixes=$((fixes + 1))
  read_ca
  bad=$(printf '%s\n%s\n' "$m" "$v" | grep -v -c -x -F "$s" || true)
  [ "$bad" -eq 0 ] || fail "웹훅 caBundle 을 고쳤는데도 ${bad}개가 Secret 의 CA 와 다름"
}

# 2 · 3. Gateway 와 TargetGroupBinding — 맞을 때까지 기다린다. 기다리는 동안 웹훅 인증서도 매번 맞춘다.
while :; do
  ensure_ca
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

# 준비가 끝난 뒤에도 Argo CD 의 늦은 동기화가 웹훅을 다시 쓸 수 있다 — SETTLE_SECONDS 동안 지켜보며 맞춘다.
settle_end=$(( $(date +%s) + SETTLE_SECONDS ))
while [ "$(date +%s)" -lt "$settle_end" ]; do
  ensure_ca
  sleep 15
done
ensure_ca

note="웹훅 인증서 일치"
[ "$fixes" -gt 0 ] && note="웹훅 인증서 ${fixes}번 고침(#274)"
summary "| 입구 점검 | ✅ ${note} · $state |"
echo "입구 점검 통과 — ${note} · $state"
