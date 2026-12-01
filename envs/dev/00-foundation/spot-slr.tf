# EC2 스팟 서비스 연결 역할(#142) — AWSServiceRoleForEC2Spot
#
# - 스팟 인스턴스를 요청하려면 계정에 이 역할이 있어야 한다. 처음 요청할 때 EC2 가 자동으로 만들려 하지만,
#   요청한 주체에게 iam:CreateServiceLinkedRole 권한이 있어야 한다.
# - 2026-12-01 발견: Karpenter 컨트롤러 역할에는 이 권한이 없어 CreateFleet 이
#   AuthFailure.ServiceLinkedRoleCreationNotPermitted 로 실패 → NodePool apps 의 스팟이 항상 실패하고 온디맨드로만 떴다.
# - 컨트롤러에 권한을 주지 않고 여기서 한 번 만든다(최소 권한): 파드에서 도는 컨트롤러가 계정에 IAM 역할을
#   만들 수 있게 할 이유가 없다. 역할은 계정에 하나만 있으면 된다. Karpenter 문서도 미리 만들라고 안내한다.
# - 신뢰 주체는 spot.amazonaws.com 하나, 권한은 AWS 관리 정책(AWSEC2SpotServiceRolePolicy)으로 고정 — 우리가 바꿀 수 없다.
# - 상시 스택에 두는 이유: 매일 지우면 다음 날 스팟이 다시 실패한다. 다른 스팟 사용이 없어도 남겨 두는 데 비용은 없다.
# - 요금 0, 계정 상태 변화 없음(Organizations 무관). 감시 규칙 ci-role-change 는 GitHubActions* 만 보므로 알림 없음.

resource "aws_iam_service_linked_role" "spot" {
  aws_service_name = "spot.amazonaws.com"
  # description · custom_suffix 는 두지 않는다 — 서비스마다 지원이 달라 적용이 실패할 수 있고, 이름은 AWS 가 정한다.
}
