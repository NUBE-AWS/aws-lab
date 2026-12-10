# 20-cluster

EKS 클러스터 · 시스템 노드 그룹 · 애드온 · Karpenter(AWS 쪽). **매일 켜고 작업 뒤 지우는 스택**이다(설계 3.2 · 3.3).

켜기 · 끄기는 [운영 안내](../../../docs/operations.md) 「매일 켜기 · 끄기」(#41): 아침 `terraform-apply` 수동 실행(`UP`), 작업 뒤 `emergency-down`(`DOWN`).

## 켜기 전에

| 확인 | 이유 |
|---|---|
| 10-network NAT 기본값 `true`(#55로 병합됨). NAT는 PR 병합(CI apply)으로만 바꾸고, 로컬 `-var enable_nat_gateway=true` 로 apply 하지 않는다(#41 결정 4) | 꺼져 있으면 `nat_precondition` 에서 멈춘다. 로컬 `-var` 는 다음 CI apply 에서 기본값으로 되돌아간다 |
| IAM 그룹 `aws-lab-admins` 에 자기 사용자가 들어 있음 | 비어 있으면 `cluster_admins_precondition` 에서 멈춘다. 들어 있지 않은 사람은 `kubectl` 을 못 쓴다 |
| 허용 주소: GitHub Secret `TF_VAR_CLUSTER_PUBLIC_ACCESS_CIDRS` 와 로컬 `*.auto.tfvars` 가 같은 값 | 둘이 다르면 로컬 plan 과 CI apply 가 서로 허용 목록을 되돌린다(#36) |

로컬 `terraform.auto.tfvars`(Git 제외, 로컬 plan 용):

```hcl
cluster_endpoint_public_access_cidrs = ["<공인 IP>/32"]
```

## 켠 뒤: 접속 · 확인

수동 실행(`UP`)이 끝나면(약 15~20분) 각자 PC에서 kubeconfig 를 받는다. `aws login` 으로 MFA 세션이어야 한다(그룹 `aws-lab-admins` 의 MFA 거부 정책).

```powershell
aws eks update-kubeconfig --region ap-northeast-2 --name aws-lab-dev
kubectl get nodes -L node-role                 # 시스템 노드 2대 Ready, node-role=system
kubectl get pods -n kube-system -o wide        # coredns · ebs-csi-controller 가 시스템 노드에 Running
```

- `kubectl` 이 `Unauthorized` 면: 자기 사용자가 `aws-lab-admins` 에 들어 있는지, 들어간 뒤 클러스터를 새로 켰는지 확인한다(액세스 항목은 apply 때 만들어진다).
- 아침 켜기(`UP`)와 `emergency-down`(`DOWN`)은 겹쳐 돌리지 않는다. 대기열이 달라 상태 잠금을 두고 겨룬다.
- 클러스터는 매번 새로 만들어지므로 kubeconfig 의 인증서 · 주소도 바뀐다. 켤 때마다 `update-kubeconfig` 를 다시 한다.

## 클러스터 관리자 추가 · 제거(#50)

1. 콘솔: IAM → 사용자 그룹 → `aws-lab-admins` → 사용자 추가 · 제거
2. 다음 켜기(수동 실행)부터 반영된다. 켜져 있는 동안 바로 반영하려면 20-cluster 를 다시 apply.

멤버를 코드에 적지 않는 이유: 공개 저장소에 사용자 이름 · ARN 을 남기지 않기 위해서다.

## Pod Identity 역할(설계 4.2)

파드의 AWS 권한은 ServiceAccount 마다 역할 하나로만 준다(업무 앱 파드에는 없음). 신뢰 정책은 모두 같은 세 조건(클러스터 · 네임스페이스 · ServiceAccount)이다.

| ServiceAccount | 역할 이름 | 권한 | 파일 |
|---|---|---|---|
| `kube-system/ebs-csi-controller-sa` | `aws-lab-dev-ebs-csi` | `AmazonEBSCSIDriverPolicy` | `ebs-csi.tf` |
| `kube-system/karpenter` | `aws-lab-dev-karpenter` | Karpenter 모듈 정책(인라인) | `karpenter.tf` |
| `kube-system/aws-node` | `aws-lab-dev-vpc-cni` | `AmazonEKS_CNI_Policy`(연결은 `main.tf` 의 vpc-cni 애드온). 노드 역할(시스템 · Karpenter)에는 CNI 정책 없음(#97) | `vpc-cni.tf` |
| `kube-system/aws-load-balancer-controller` | `aws-lab-dev-lbc` | 공식 IAM 정책 v3.7.0 그대로(`policies/`) | `pod-identity.tf` |
| `kube-system/external-dns` | `aws-lab-dev-external-dns` | `aws.nube.it.kr` 영역 하나 — 변경은 `*.aws.nube.it.kr` 만(꼭대기 NS · SOA 제외), 조회 | `pod-identity.tf` |
| `external-secrets/external-secrets` | `aws-lab-dev-external-secrets` | `aws-lab/*` 비밀 읽기 | `pod-identity.tf` |
| `platform-jobs/db-account` | `aws-lab-dev-db-account` | `rds!db-*` 읽기, `aws-lab/*/*/db` 에 `PutSecretValue` | `pod-identity.tf` |

- 컨트롤러(Helm 차트)의 `serviceAccount.name` · 설치 네임스페이스가 위 표와 다르면 파드가 자격 증명을 받지 못한다.
- LBC 판을 올릴 때는 `policies/` 의 정책 파일과 차트 판을 같은 PR 에서 바꾼다(#81).

## 끄기 전에: PVC 삭제 ⚠️

EBS CSI 드라이버가 PVC 로 만든 EBS 볼륨은 **Terraform 상태 밖**이다. PVC 를 지우지 않고 클러스터를 destroy 하면 볼륨이 남아 요금이 계속 나간다(gp3 GB당 월 약 0.09달러, 서울).

```powershell
kubectl get pvc -A                         # 남은 PVC 확인
kubectl delete pvc -n <네임스페이스> <이름>   # StorageClass reclaimPolicy 가 Delete 면 볼륨도 지워진다
kubectl get pv                             # PV 가 사라졌는지 확인
```

destroy 한 뒤 남은 볼륨 확인(`available` = 어디에도 붙지 않음):

```powershell
aws ec2 describe-volumes --region ap-northeast-2 --filters Name=status,Values=available --query "Volumes[].{id:VolumeId,size:Size,created:CreateTime}" --output table
```

남은 볼륨은 야간 점검(#28)의 「연결 안 된 EBS」로도 23시에 알림이 온다.
