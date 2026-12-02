# VPC CNI(aws-node)의 전용 Pod Identity 역할(#97, 설계 4.2 · 10장 카드 「VPC CNI의 전용 Pod Identity 역할」)
#
# - 지금 AmazonEKS_CNI_Policy(ENI · IP 관리)는 노드 역할에도 붙어 있어 노드 위 모든 파드가 그 권한을 빌릴 수 있다.
#   전용 역할로 옮기면 그 권한이 kube-system/aws-node 에만 남는다.
# - 순서(설계 10장): (1) 전용 역할 + 연결 → (2) aws-node 가 그 역할로 기동하는지 확인 → (3) 노드 역할에서 CNI 정책 떼기.
#   이 파일은 (1)이다. (3)은 새로 켠 클러스터(UP)에서 (2)를 확인한 뒤 별도 PR — 건너뛰면 노드가 네트워크를 못 꾸릴 수 있다.
# - 애드온이 Pod Identity 를 받는 것은 describe-addon-configuration(vpc-cni v1.22.4-eksbuild.14, 2026-11-30)으로 확인:
#   ServiceAccount aws-node, 권장 정책 AmazonEKS_CNI_Policy. 연결은 main.tf 의 addons.vpc-cni 에 있다(ebs-csi 와 같은 방식).
# - 신뢰 정책은 ebs-csi.tf · karpenter.tf · pod-identity.tf 와 같은 세 조건.

locals {
  vpc_cni_namespace       = "kube-system"
  vpc_cni_service_account = "aws-node"

  # main.tf 의 addons.vpc-cni.configuration_values. 스위치가 꺼져 있으면 지금과 같은 JSON({"enableNetworkPolicy":"true"})
  # 이라 plan 에 변경이 없다.
  vpc_cni_configuration = merge(
    { enableNetworkPolicy = "true" },
    var.enable_policy_event_logs ? {
      nodeAgent = {
        enablePolicyEventLogs = "true" # 허용 · 거부 판정을 노드의 /var/log/aws-routed-eni/network-policy-agent.log 에 남긴다
        enableCloudWatchLogs  = "true" # 그 판정을 CloudWatch Logs 로도 보낸다(노드 · 파드가 바뀌어도 한곳에서 조회)
      }
    } : {}
  )
}

data "aws_iam_policy_document" "vpc_cni_trust" {
  statement {
    sid     = "PodIdentity"
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/eks-cluster-name"
      values   = [var.cluster_name]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = [local.vpc_cni_namespace]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = [local.vpc_cni_service_account]
    }
  }
}

resource "aws_iam_role" "vpc_cni" {
  name               = "${var.cluster_name}-vpc-cni"
  description        = "VPC CNI (Pod Identity, kube-system/aws-node only)"
  assume_role_policy = data.aws_iam_policy_document.vpc_cni_trust.json
}

resource "aws_iam_role_policy_attachment" "vpc_cni" {
  role       = aws_iam_role.vpc_cni.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKS_CNI_Policy"
}

# 네트워크 정책 판정 기록(#102 18.2 거부 시험의 「거부가 남는 곳」, 설계 「정책 판정 기록」)
#
# - 스위치 var.enable_policy_event_logs(기본 false). 꺼져 있으면 애드온 설정 · 권한 모두 지금과 같다.
#   판정 로그는 연결 수에 비례해 CloudWatch Logs 수집 요금(서울 GB당 약 0.76달러)이 나간다 → 거부 시험하는 날만 켜고, 끝나면 끈다.
# - 키: describe-addon-configuration(vpc-cni v1.22.4-eksbuild.14, 2026-12-02 조회)의 nodeAgent 에
#   enablePolicyEventLogs · enableCloudWatchLogs 가 있다(문자열 "true"). 거부만 남기는 policyEventLogsScope 는 이 판의 스키마에 없다.
# - 로그 그룹: EKS 문서(network-policies-troubleshooting)와 에이전트 소스(aws-network-policy-agent pkg/ebpf/events/events.go)
#   모두 /aws/eks/<클러스터>/cluster 다. 컨트롤 플레인 감사 로그용으로 main.tf 의 EKS 모듈이 이미 만들고 보존 7일이다 →
#   새 그룹을 만들지 않고 그 그룹을 같이 쓴다(로그 스트림 이름 aws-network-policy-agent-audit-<uuid>).
#   ⚠️ 이 그룹은 20-cluster 가 만들고 지운다 → DOWN 하면 판정 로그도 같이 사라진다. 그룹 이름은 에이전트에 고정이라
#   00-foundation 같은 상시 그룹으로 돌릴 수 없다. 증거는 DOWN 전에 Logs Insights 결과(DENY 줄)를 #102 에 붙여 남긴다.
# - 권한: 에이전트는 aws-node 파드의 컨테이너라 aws-node 의 Pod Identity 역할(aws_iam_role.vpc_cni)로 부른다.
#   문서 예시는 DescribeLogGroups · CreateLogGroup · CreateLogStream · PutLogEvents 를 자원 * 에 주지만, 여기서는 좁힌다:
#   쓰기(CreateLogStream · PutLogEvents)는 위 그룹 하나만, CreateLogGroup 은 뺀다 — 에이전트는 DescribeLogGroups 첫 쪽에
#   그룹이 보이면 만들지 않는다(소스 ensureLogGroupExists). 보존 무기한 그룹이 생기는 것도 이걸로 막는다.
#   확인 필요(켜는 날): 그룹 확인이 실패하면 에이전트 초기화가 에러로 끝난다(소스 bpf_client.go: 「unable to initialize event
#   buffer for Policy event exiting」, 2026-12-02 main 브랜치 기준 — 이 애드온 판에 든 에이전트 판과 다를 수 있음) →
#   aws-network-policy-agent 컨테이너가 재시작을 반복할 수 있다. 원인 후보: ① 로그 그룹이 50개를 넘어 첫 쪽에 안 보여
#   CreateLogGroup 을 부름(AccessDenied) ② 같은 apply 로 붙인 인라인 정책이 아직 퍼지기 전에 aws-node 가 새로 뜸.
#   확인: kubectl -n kube-system get pods -l k8s-app=aws-node(재시작 수) · 그 컨테이너 로그의 「unable to validate log group presence」.
#   ②면 kubectl -n kube-system rollout restart ds/aws-node, ①이면 스위치를 끄는 PR 로 되돌리고 따로 고친다.
# - 문서 주의: 판정 기록에는 aws-network-policy-agent 컨테이너에 vCPU 가 더 든다고 적혀 있다 → 켠 날 노드 CPU 를 같이 본다.
#
# Trivy AWS-0057(자원 *): DescribeLogGroups 는 자원을 지정할 수 없는 읽기 전용 동작이다.
data "aws_iam_policy_document" "vpc_cni_policy_event_logs" {
  statement {
    sid = "WritePolicyEventLogsToClusterLogGroup"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    # 그룹 ARN 뒤의 :* 가 :log-stream:<이름> 까지 덮는다.
    resources = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:/aws/eks/${var.cluster_name}/cluster:*"]
  }

  statement {
    sid       = "DescribeLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }
}

#trivy:ignore:AWS-0057
resource "aws_iam_role_policy" "vpc_cni_policy_event_logs" {
  count = var.enable_policy_event_logs ? 1 : 0

  name   = "network-policy-event-logs"
  role   = aws_iam_role.vpc_cni.id
  policy = data.aws_iam_policy_document.vpc_cni_policy_event_logs.json
}
