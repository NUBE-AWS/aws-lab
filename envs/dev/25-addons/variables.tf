variable "region" {
  description = "자원을 만들 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "tags" {
  description = "모든 자원에 붙일 공통 태그(비용을 프로젝트·스택별로 보기 위함)"
  type        = map(string)
  default = {
    Project     = "aws-lab"
    Environment = "dev"
    ManagedBy   = "terraform"
  }
}

# 판 고정(설계 10장 「Argo CD 판」, #91): argo-helm 색인 2026-11-30 조회 — 10.20.0(앱 v3.6.3, 11-25)이 최신.
# Argo CD 시험표(docs/operator-manual/tested-kubernetes-versions.md, v3.6.3)에서 3.6 은 Kubernetes 1.37 · 1.36 · 1.35 · 1.34.
variable "argocd_chart_version" {
  description = "argo-cd Helm chart version (app v3.6.3, tested with Kubernetes 1.37)."
  type        = string
  default     = "10.20.0"
}

variable "argocd_apps_chart_version" {
  description = "argocd-apps Helm chart version (projects and the root Application)."
  type        = string
  default     = "2.0.10"
}

variable "quay_cache_prefix" {
  description = "ECR pull-through cache prefix for quay.io. Must be in the 00-foundation output cache_prefixes (checked by a precondition)."
  type        = string
  default     = "quay"
}

variable "ecr_public_cache_prefix" {
  description = "ECR pull-through cache prefix for public.ecr.aws. Must be in the 00-foundation output cache_prefixes (checked by a precondition)."
  type        = string
  default     = "ecr-public"
}

variable "platform_source_repos" {
  description = "Source repos the platform project accepts (design 7.3). This repo, plus the platform apps' Helm chart repos added in PR 2 and later. Never *."
  type        = list(string)
  # 차트 저장소는 gitops/root/templates/<앱>.yaml 의 repoURL 과 글자까지 같아야 한다(끝의 / 포함). 다르면 동기화 거부.
  # 목록을 바꾸면 25-addons 를 다시 적용해야 프로젝트에 반영된다(병합 push 는 25-addons 를 적용하지 않음, #93).
  default = [
    "https://github.com/NUBE-AWS/aws-lab",
    "https://kyverno.github.io/kyverno/", # Kyverno 차트 3.10.0 (#98, 가이드 15장)
    # 가이드 16장(#98 PR 4a) — 컨트롤러 차트와 Gateway API CRD
    "https://github.com/kubernetes-sigs/gateway-api",  # Gateway API 표준 CRD v1.6.0(git)
    "https://aws.github.io/eks-charts",                # AWS Load Balancer Controller 3.7.0
    "https://kubernetes-sigs.github.io/external-dns/", # external-dns 1.24.0
    "https://charts.external-secrets.io",              # External Secrets 2.15.0
    "https://charts.jetstack.io",                      # cert-manager v1.21.3 — LBC 웹훅 인증서(#274)
    "public.ecr.aws/karpenter",                        # Karpenter 1.15.3(OCI, oci:// 없이 — Argo CD 렌더링 확인)
  ]

  validation {
    condition     = !contains(var.platform_source_repos, "*")
    error_message = "platform_source_repos must not contain *."
  }
}

# argocd 는 넣지 않는다 — 그 네임스페이스에 닿는 프로젝트는 사실상 관리자 권한을 갖는다(설계 7.3).
variable "platform_namespaces" {
  description = "Destination namespaces of the platform project (design 5.3 system exceptions without argocd, plus platform-jobs)."
  type        = list(string)
  default     = ["kube-system", "kyverno", "external-secrets", "amazon-cloudwatch", "platform-jobs", "gateway"]

  validation {
    condition     = !contains(var.platform_namespaces, "argocd") && !contains(var.platform_namespaces, "*")
    error_message = "platform_namespaces must not contain argocd or *."
  }
}

# 업무 앱 NetBox · GLPI(#148) · n8n(#167). platform-jobs · kube-system · argocd 는 넣지 않는다(설계 4.4).
variable "app_namespaces" {
  description = "Destination namespaces of the apps project (design 7.3)."
  type        = list(string)
  default     = ["netbox", "glpi", "n8n"]

  validation {
    condition     = length(setintersection(var.app_namespaces, ["argocd", "kube-system", "platform-jobs", "*"])) == 0
    error_message = "app_namespaces must not contain argocd, kube-system, platform-jobs or *."
  }
}

variable "git_repo_url" {
  description = "GitOps repository (design 7.3: gitops/ in NUBE-AWS/aws-lab). Public, so no credentials."
  type        = string
  default     = "https://github.com/NUBE-AWS/aws-lab"
}

variable "git_revision" {
  description = "Git revision the root Application tracks. main, so only merged changes are deployed (design 7.5)."
  type        = string
  default     = "main"
}

variable "root_path" {
  description = "Path of the root chart. Added in PR 2 (guide chapter 14); until then the root Application shows a sync error."
  type        = string
  default     = "gitops/root"
}

# 개인 값 — 코드에 적지 않는다. 로컬은 적용하는 창에서 $env:TF_VAR_allowed_cidrs 로 준다(docs/operations.md).
# CI(#93 이후)는 Secret TF_VAR_CLUSTER_PUBLIC_ACCESS_CIDRS(엔드포인트 허용 주소, 같은 두 사람의 /32)를 이 변수에도 넣는 안(#93에서 확정) — destroy 때도 필요.
# 이 값은 Terraform 상태와 루트 Application 객체에 남는다(공개 저장소에는 올라가지 않음).
variable "allowed_cidrs" {
  description = "Source addresses the ALB accepts (the two people, design 3.4)."
  type        = list(string)

  validation {
    condition     = length(var.allowed_cidrs) > 0 && !contains(var.allowed_cidrs, "0.0.0.0/0")
    error_message = "allowed_cidrs must not be empty and must not contain 0.0.0.0/0."
  }
}
