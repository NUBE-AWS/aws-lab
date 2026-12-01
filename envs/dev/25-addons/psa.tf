# argocd 네임스페이스의 Pod Security Admission 라벨(#160 PR-c).
#
# 왜: argocd 네임스페이스에는 PSA 라벨이 없어 특권 · hostNetwork 파드가 제한 없이 허용됐다(2026-12-01 서버 측 dry-run).
#     다른 예외 네임스페이스(default · kube-public · kube-node-lease · kyverno · external-secrets)는 gitops base 가 붙였다
#     (gitops/base/system-namespaces-psa.yaml, #165). 시나리오는 #160 댓글.
# 왜 여기(Terraform)인가:
#   - 설계 7.3 — argocd 네임스페이스에 닿는 것은 bootstrap 프로젝트뿐. base 는 platform 프로젝트라 그 경계를 우회하게 된다.
#   - 그런데 bootstrap 프로젝트는 클러스터 범위 자원을 하나도 허용하지 않는다(Application · AppProject · ExternalSecret ·
#     HTTPRoute 만) → Namespace 라벨을 Git(root)으로 붙일 수 없다. 그래서 Argo CD 를 설치하는 이 스택에서 붙인다.
# 방식: kubernetes_labels — Server-Side Apply 로 이 라벨 필드만 소유한다. 네임스페이스는 helm_release.argocd 가
#   create_namespace 로 만들고 그대로 그 소유(삭제도 destroy 때 helm 이 함). 라벨을 지우는 것은 이 자원의 destroy.
# - restricted 근거: 지금 argocd 파드 6개 dry-run 경고 0, 차트 훅 Job(redis-secret-init) 렌더 결과 restricted 조건 충족.
#   라벨은 릴리스 설치 뒤 붙으므로 처음 뜨는 파드는 검사 전이고, 이후 재시작 · 업그레이드부터 적용된다.
# - argo-cd 차트 판을 올릴 때: kubectl label ns argocd pod-security.kubernetes.io/enforce=restricted --dry-run=server --overwrite
#   로 경고가 없는지 먼저 본다(경고가 있으면 그 파드가 다음 재시작에서 거부됨).
# - 검토한 대안(2026-12-01 결정 — C 안 = 이 방식, #171 리뷰 · 댓글)
#   - D: argo-cd 차트 extraObjects 에 라벨 붙은 Namespace + create_namespace = false — 새 provider 가 없고 Helm 이
#     Namespace 를 먼저 만들어 첫 파드부터 검사되는 장점. 하지만 지금 네임스페이스는 Helm 소유가 아니라, 클러스터가
#     떠 있을 때 25-addons 를 사람이 적용하면 invalid ownership metadata 로 실패한다. UP 중 사람 적용이 실제로 있어
#     (2026-12-01) 운영 함정을 피하는 쪽을 택했다.
#   - Kyverno 정책: Kyverno 가 멈추거나 업그레이드 중이면 통제도 멈춤(PSA 는 API 서버 내장이라 무관).
#   - kubectl label local-exec: 상태 관리가 안 되고 실행 환경에 기댐.
#   대가는 kubernetes provider 의존성 하나 — 판 고정 · 잠금 파일 체크섬 · HashiCorp 서명으로 관리.
resource "kubernetes_labels" "argocd_psa" {
  api_version = "v1"
  kind        = "Namespace"

  metadata {
    name = helm_release.argocd.namespace
  }

  labels = {
    "pod-security.kubernetes.io/enforce" = "restricted"
    "pod-security.kubernetes.io/warn"    = "restricted"
    "pod-security.kubernetes.io/audit"   = "restricted"
  }

  field_manager = "terraform-aws-lab-psa"
}
