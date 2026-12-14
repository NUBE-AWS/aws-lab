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

variable "cluster_name" {
  description = "EKS 클러스터 이름. 10-network 의 cluster_name(서브넷 karpenter.sh/discovery 태그 값)과 같아야 한다"
  type        = string
  default     = "aws-lab-dev"
}

variable "kubernetes_version" {
  description = "EKS 판(설계 3.2). 표준 지원이 끝나기 전에 올린다"
  type        = string
  default     = "1.37"
}

# 기본값 없음 — 빠뜨리면 plan 이 멈춘다. 로컬은 Git 제외 *.auto.tfvars, CI 는 Secret(#36).
variable "cluster_endpoint_public_access_cidrs" {
  description = "EKS 공개 엔드포인트에 접속을 허용할 주소(두 사람의 /32)"
  type        = list(string)

  validation {
    condition     = length(var.cluster_endpoint_public_access_cidrs) > 0 && !contains(var.cluster_endpoint_public_access_cidrs, "0.0.0.0/0")
    error_message = "공개 엔드포인트 허용 주소에 0.0.0.0/0 을 넣지 않습니다. 두 사람의 주소(/32)만 적습니다."
  }
}

variable "addon_versions" {
  description = "관리형 애드온 판(설계 3.2: 판은 코드에 고정). 2026-11-27 서울 리전 EKS 1.37 기본 판"
  type        = map(string)
  default = {
    vpc-cni                = "v1.22.4-eksbuild.14"
    coredns                = "v1.14.7-eksbuild.35"
    kube-proxy             = "v1.37.0-eksbuild.39"
    eks-pod-identity-agent = "v1.4.1-eksbuild.3"
    aws-ebs-csi-driver     = "v1.68.1-eksbuild.1"
    # 2026-11-30 조회(EKS 1.37 기본 판):
    #   aws eks describe-addon-versions --addon-name metrics-server --kubernetes-version 1.37
    #     --query 'addons[0].addonVersions[?compatibilities[0].defaultVersion].addonVersion'
    metrics-server = "v0.9.1-eksbuild.2"
    # 2026-12-02 조회(EKS 1.37 기본 판, #189 — 스위치를 켤 때만 쓰임):
    #   aws eks describe-addon-versions --addon-name amazon-cloudwatch-observability --kubernetes-version 1.37
    amazon-cloudwatch-observability = "v8.0.1-eksbuild.1"
    # 2026-12-03 조회(EKS 1.37 기본 판, #231 — 스위치를 켤 때만 쓰임). GuardDuty 문서 지원표: v1.17.4 = EKS 1.31~1.37.
    #   aws eks describe-addon-versions --addon-name aws-guardduty-agent --kubernetes-version 1.37
    aws-guardduty-agent = "v1.17.4-eksbuild.2"
  }

  validation {
    condition     = alltrue([for k, v in var.addon_versions : !startswith(v, "PLACEHOLDER")])
    error_message = "addon_versions 에 자리표시(PLACEHOLDER) 판이 남아 있습니다. describe-addon-versions 로 조회한 판을 넣습니다."
  }
}

# 관측 애드온 스위치(#189, 설계 3.2) — cloudwatch-observability.tf
variable "enable_cloudwatch_observability" {
  description = "Container Insights 애드온(amazon-cloudwatch-observability)을 켤지(#189). 켜면 CloudWatch 지표 · 로그 요금이 나간다"
  type        = bool
  # 2026-12-02 「하루 켜서 비용 보기」(#189) — 다음 날 Cost Explorer 로 CloudWatch 청구를 보고 계속 켤지 정한다. 끄려면 false 로 되돌리는 PR.
  default = true
}

# 네트워크 정책 판정 기록 스위치(#102 18.2, 설계 「거부가 남는 곳」) — vpc-cni.tf
variable "enable_policy_event_logs" {
  description = "VPC CNI 네트워크 정책 판정 기록(nodeAgent.enablePolicyEventLogs)을 켜고 CloudWatch Logs(/aws/eks/<클러스터>/cluster)로 보낼지(#102). 양에 비례해 요금이 나가므로 거부 시험하는 날만 켠다"
  type        = bool
  # 2026-12-02 18.2 시험에 한 번 켰다(#205) → 결과는 #102. 4분에 약 7MB(대부분 헬스 체크 · DNS 의 ACCEPT 줄,
  # 이 판에는 거부만 남기는 설정 없음) → 상시로 켜면 하루 수 GB 라 끈다. 다시 시험하는 날만 true 로 바꾸는 PR.
  # 2026-12-14 발표 영상 촬영(#285)에 켠다 — 거부 판정을 CloudWatch Logs Insights 그래프로 찍은 뒤 false 로 되돌리는 PR.
  default = true
}

# GuardDuty 런타임 에이전트 스위치(#231) — guardduty-agent.tf
variable "enable_guardduty_agent" {
  description = "GuardDuty 런타임 모니터링 에이전트(EKS 애드온 aws-guardduty-agent)를 설치할지(#231). 00-foundation 의 RUNTIME_MONITORING 이 켜져 있어야 동작한다"
  type        = bool
  default     = true
}
