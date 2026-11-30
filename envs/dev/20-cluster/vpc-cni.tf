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
