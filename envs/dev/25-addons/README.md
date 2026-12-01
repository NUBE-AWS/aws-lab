# 25-addons

클러스터 안의 시작점 — Argo CD · 프로젝트 3개(`bootstrap` · `platform` · `apps`) · 루트 Application(설계 7.2 · 7.3, 가이드 13장, #91). **매일 켜고 작업 뒤 지우는 스택**이다.

| | 지금(#93 전) | #93 이후(개발 환경 한정) |
|---|---|---|
| 켤 때 | `UP`(00 → 10 → 20 → 30) 뒤 **사람이 로컬에서** 이 스택 `apply`(아래 「켤 때」) | `UP`이 30 다음에 이 스택까지 `apply` |
| 끌 때 | **사람이** 「끄기 전에」(설계 8.3 1항) → 이 스택 `destroy` → `DOWN`(30 → 20 → 10). 이 스택에 자원이 남아 있으면 `DOWN`이 멈춘다(#77) | `DOWN`이 8.3 1항 → 이 스택 `destroy` → 30 → 20 → 10 |
| CI 의 클러스터 접근 | 없음(엔드포인트는 두 사람 `/32`, CI 역할 액세스 항목 없음, 설계 7.4) | **실행 중에만** 러너 IP `/32` · 적용 역할 임시 액세스 항목, 끝나면 되돌림(`always()`) |

- PR plan 은 #93 이후에도 이 스택을 건너뛴다(plan 역할은 읽기 전용이라 임시 허용을 만들 수 없음) — 이 스택의 PR 은 plan 없이 리뷰한다.
- 운영 단계로 넘어가면 #93 의 임시 허용을 지우고 사람이 하는 방식(로컬 정리 스크립트 + 비상용 태그 정리)으로 되돌린다(#93 「되돌리는 조건」).
- 아래 절차는 **지금(#93 전)** 사람이 하는 방법이다. #93 이후에도 로컬에서 직접 적용 · 삭제할 때 그대로 쓴다.

## 켤 때: 적용

`aws login`(MFA 세션)이고 `kubectl`이 되는 사람(`aws-lab-admins` 멤버)이 한다. exec 인증(`aws eks get-token`)이 그 사람의 신원으로 클러스터에 접속한다.

```powershell
$env:TF_VAR_allowed_cidrs = '["<주소 1>/32","<주소 2>/32"]'   # ALB가 받을 두 사람의 주소 — 문서 · 커밋에 적지 않는다
cd envs\dev\25-addons
terraform init -backend-config=../backend.hcl
terraform plan -out addons.tfplan    # 처음: helm_release 2개 add. 그 밖의 변경이 보이면 적용하지 않는다
terraform apply addons.tfplan
Remove-Item addons.tfplan           # plan 파일에는 값이 들어 있다(*.tfplan 은 Git 제외)
```

- 환경 변수는 그 PowerShell 창에서만 유지된다. 창을 닫으면 다시 넣는다.
- `allowed_cidrs` 값은 Terraform 상태(S3)와 루트 Application 객체에 남는다. 공개 저장소에는 올라가지 않는다.
- 첫 적용에서 두 번째 릴리스(`argocd-apps`)가 plan 에서 실패하면(Application · AppProject 종류가 아직 없음): 그날 한 번만 `terraform apply -target=helm_release.argocd` 로 Argo CD 를 먼저 설치하고, 이어서 대상 없이 전체를 적용한다. 이유를 PR · 이슈에 남긴다(가이드 13.6).

## 켠 뒤: 확인

```powershell
kubectl -n argocd get pods                                                       # 모두 Running, dex 파드 없음
kubectl -n argocd get pods -o jsonpath="{.items[*].spec.containers[*].image}"    # 모두 <계정 ID>.dkr.ecr.ap-northeast-2.amazonaws.com/ 로 시작
kubectl -n argocd get appprojects                                                # default · bootstrap · platform · apps
kubectl -n argocd get application root -o jsonpath="{.spec.project}"             # bootstrap
kubectl top nodes                                                                # 시스템 노드 여유(metrics-server, #77)
```

- 루트 Application 은 `gitops/root` 가 저장소에 생기기 전(#76 PR 2)에는 **동기화 오류가 정상**이다.
- 이미지 주소 출력에는 계정 ID 가 들어 있다 — 이슈 · PR 에 붙일 때는 가린다.

## 끄기 전에: 설계 8.3 1항

클러스터가 만든 AWS 자원(ALB · EBS · Karpenter EC2 · DNS 레코드)은 Terraform 상태에 없다. 만든 컨트롤러가 살아 있을 때 지워야 하므로 순서를 지킨다.

1. 루트 Application 자동 동기화 끄기
2. 업무 앱 → `Gateway`(ALB · DNS 레코드 사라졌는지) → NodePool(NodeClaim · EC2 사라졌는지) → 컨트롤러 Application 순서로 삭제
3. PVC 삭제(20-cluster README)
4. 이 스택 삭제:

```powershell
cd envs\dev\25-addons
terraform destroy          # argocd-apps 가 먼저, argocd 가 나중에 지워진다
terraform state list       # 비어 있어야 DOWN 이 진행된다
```

- 하위 Application(PR 2 이후)이 없는 지금은 1 · 2 단계에 지울 것이 없다 → `terraform destroy` 만 하면 된다.
- 루트에는 자원 삭제 finalizer 가 없어, 릴리스를 지워도 하위 Application 과 그 자원은 지워지지 않는다. 그래서 1 · 2 단계는 건너뛸 수 없다(가이드 13.10).

## 알려진 공백

- ~~`certificate_arn` 빈 값~~ → 해소(#94): `00-foundation` 이 발급된 인증서 ARN 을 내고, `remote-state.tf` 는 `try` 없이 읽는다. 출력이 없으면 25-addons plan 이 멈춘다(00-foundation 적용 · 발급부터 확인).
- `default` 프로젝트는 아직 모든 출처 · 목적지를 허용한다 — PR 2 의 wave 0 에서 비운다. 그 전에는 Application 을 만들 수 있는 사람이 관리자 두 사람뿐인 것으로 막는다.
