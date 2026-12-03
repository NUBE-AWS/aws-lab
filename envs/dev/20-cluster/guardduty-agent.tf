# GuardDuty 런타임 모니터링 에이전트 — EKS 애드온 aws-guardduty-agent(#231, 설계 5.4)
#
# - 00-foundation 이 RUNTIME_MONITORING 을 켜고 「자동 에이전트 관리」(EKS_ADDON_MANAGEMENT)는 끈다 → 에이전트는 여기서 직접 설치한다.
#   자동 관리를 켜면 GuardDuty 가 VPC 에 Terraform 밖 엔드포인트 · 보안 그룹(GuardDutyManaged)을 만들어 매일 10-network destroy 가
#   막혔다(#26 · #44). 에이전트가 이벤트를 보내는 guardduty-data 엔드포인트는 10-network 가 만든다.
# - 스위치 var.enable_guardduty_agent(기본 true). 새 UP 에서 문제가 나면 false 로 되돌리는 PR 한 줄.
# - 하는 일: 노드마다 DaemonSet 파드 1개(네임스페이스 amazon-guardduty)가 eBPF 로 프로세스 · 파일 · 네트워크 이벤트를 모아 GuardDuty 로 보낸다.
#   요청 CPU 200m · 메모리 256Mi, 한도 1000m · 1024Mi(GuardDuty 문서 「CPU and memory limits」). 설정은 기본값 그대로.
# - IAM 역할 · Pod Identity 는 없다(GuardDuty 문서의 설치 절차에 없음 — 애드온만 만든다).
# - 정책 예외: amazon-guardduty 네임스페이스는 security-tier 예외, 에이전트 레지스트리(732248494576)는 그 네임스페이스에서만
#   allowed-registries 허용(gitops/policies, #231 선행 PR).
# - 확인 필요(켜는 날, #231): 설정 스키마(v1.17.4-eksbuild.2)에 tolerations 키가 없다 — 시스템 노드(CriticalAddonsOnly 테인트)에도
#   파드가 뜨는지 DaemonSet 의 tolerations 를 직접 본다. 오늘 클러스터는 테인트 없는 Karpenter 노드가 있어 애드온 ACTIVE 만으로는
#   증명되지 않는다(#220 과 같은 함정). 다음 새 UP 에서도 확인한다.

locals {
  # main.tf 의 addons 에 합쳐진다. 꺼져 있으면 빈 맵.
  guardduty_addon = var.enable_guardduty_agent ? {
    aws-guardduty-agent = {
      addon_version = var.addon_versions["aws-guardduty-agent"]
      # 지울 때 쿠버네티스 자원을 남기지 않고, 남은 것이 있으면 덮어쓴다(cloudwatch-observability.tf 와 같은 이유).
      # 매일 DOWN 은 클러스터째 지우므로 이 값과 무관하다.
      preserve                    = false
      resolve_conflicts_on_create = "OVERWRITE"
    }
  } : {}
}
