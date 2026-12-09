#!/usr/bin/env bash
# gitops 차트를 모두 렌더링한다(#242) — security-scan.yml 의 「gitops check」 잡이 kubeconform · kyverno test 전에 부른다.
#
# - 값: Trivy 와 같은 가짜 값 파일(.github/trivy-helm-values.yaml). 계정 ID 는 AWS 문서 예시 111122223333 이고, 실제 값은 없다.
#   차트마다 필요한 키만 읽고 나머지는 무시한다. 새 required 키를 더하면 그 파일에 가짜 값을 더한다(Trivy 와 같은 규칙).
# - 출력: <출력 폴더>/<차트>.yaml 하나씩 + base(Helm 이 아닌 일반 매니페스트) 복사본.
#   그리고 Kyverno ValidatingPolicy 만 모은 <출력 폴더>/kyverno/validating-policies.yaml —
#   policies 차트와 platform/resources 의 login.yaml(httproute-login-filter)에 흩어져 있고, 같은 파일의 다른 종류
#   (ClusterNetworkPolicy 등)를 kyverno test 에 정책으로 넘기지 않으려고 문서 단위로 골라낸다.
# - 차트 렌더링이 하나라도 실패하면 바로 실패한다(set -e).
#
# 쓰임: .github/scripts/render-gitops.sh <출력 폴더>
set -euo pipefail

out=${1:?출력 폴더}
values=.github/trivy-helm-values.yaml
mkdir -p "$out/kyverno"

charts=(
  gitops/root
  gitops/policies
  gitops/platform/resources
  gitops/platform-jobs
  gitops/apps/netbox
  gitops/apps/glpi
  gitops/apps/n8n
)

for chart in "${charts[@]}"; do
  name=${chart#gitops/}
  name=${name//\//-}
  helm template "$name" "$chart" -f "$values" > "$out/$name.yaml"
  echo "렌더링: $chart → $name.yaml ($(grep -c '^kind:' "$out/$name.yaml") 개)"
done

for f in gitops/base/*.yaml; do
  cp "$f" "$out/base-$(basename "$f")"
done

# ValidatingPolicy 문서만 골라낸다. Helm 출력은 문서마다 「---」 줄로 나뉜다.
# awk 는 Ubuntu 기본(mawk)에서도 같게 돌도록 정규식 안 줄바꿈 없이 문서마다 표시(vp)만 둔다.
awk '
  /^---[[:space:]]*$/ { if (vp) printf "---\n%s", doc; doc = ""; vp = 0; next }
  /^kind: ValidatingPolicy[[:space:]]*$/ { vp = 1 }
  { doc = doc $0 "\n" }
  END { if (vp) printf "---\n%s", doc }
' "$out/policies.yaml" "$out/platform-resources.yaml" > "$out/kyverno/validating-policies.yaml"

echo "Kyverno ValidatingPolicy: $(grep -c '^kind: ValidatingPolicy' "$out/kyverno/validating-policies.yaml") 개"
