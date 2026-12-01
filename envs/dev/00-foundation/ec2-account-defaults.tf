# EC2 계정 기본값(서울) — EBS 기본 암호화 · 인스턴스 메타데이터 IMDSv2 필수 · 홉 1 (#108)
#
# 둘 다 「설정을 빠뜨린 경우의 안전망」이다. 노드 그룹 · EC2NodeClass 에 각각 적는 값(설계 3.3)을 바꾸지 않는다.
# 리전 단위 계정 설정이고, 이미 있는 볼륨 · 실행 중인 인스턴스는 바뀌지 않는다 — 새로 만드는 것부터 적용된다.
#
# ── EBS 기본 암호화 ────────────────────────────────────────────
# - 막는 위협: 암호화 옵션을 빠뜨린 볼륨 · 스냅샷이 평문으로 남는 것(스냅샷이 공유 · 유출되면 디스크 내용을 그대로 읽힘).
# - 적용 전 확인(2026-12-01, 클러스터 켜짐): 시스템 노드 2대의 루트 볼륨이 암호화되지 않음(Encrypted=false).
#   노드 그룹에 block_device_mappings 가 없어 AMI 기본값(평문)을 따른 것. 이 설정 뒤 새 노드부터 암호화된다.
# - 키: AWS 관리형 키 aws/ebs(기본값, 키 요금 없음). CMK 로 바꾸면 EKS 노드 그룹 · Auto Scaling 서비스 연결 역할에
#   키 권한을 따로 열어야 하고, 빠뜨리면 노드가 뜨지 않는다 → 이 PR 범위 밖(필요하면 별도 이슈).
#
# ── 인스턴스 메타데이터 기본값 ──────────────────────────────────
# - IMDS(169.254.169.254)는 인스턴스에 IAM 역할의 임시 자격 증명을 준다.
#   IMDSv1 은 GET 한 번으로 받을 수 있어 SSRF(앱이 공격자가 준 URL 을 대신 요청) 한 번에 자격 증명이 샌다.
#   IMDSv2 는 PUT 으로 받은 토큰이 있어야 해 단순 SSRF 로는 막힌다.
# - 홉 1: 토큰 응답이 네트워크를 한 번만 건넌다 → 노드 자신은 받고, 파드(한 홉 더)는 못 받는다.
#   파드는 노드 역할 대신 Pod Identity 로만 권한을 받는다(설계 4.2, #97 과 같은 방향).
# - ⚠️ 홉 1 이면 파드가 IMDS 로 리전 · VPC ID 를 알아낼 수 없다 → AWS Load Balancer Controller 등은 Helm 값에
#   region · vpcId 를 직접 적어야 한다(#98). 시스템 노드에는 이미 같은 제약이 있어 새로 생기는 제약은 아니다.
#   hostNetwork 파드(aws-node 등)는 노드 네트워크를 쓰므로 영향 없음.
# - http_endpoint · instance_metadata_tags 는 적지 않는다(no-preference — 인스턴스 · AMI 기본값을 따름).
#
# 요금 0, Organizations 등 계정 상태 변화 없음. 되돌리기는 자원 삭제.

resource "aws_ebs_encryption_by_default" "this" {
  enabled = true
}

resource "aws_ec2_instance_metadata_defaults" "this" {
  http_tokens                 = "required"
  http_put_response_hop_limit = 1
}
