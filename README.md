# aws-lab — AWS EKS 프로젝트

팀의 온프레미스 쿠버네티스 설계를 **AWS 관리형 서비스 위주로 재설계**하고, EKS 위에 업무 앱 세 개(NetBox · GLPI · n8n)를 올린 프로젝트입니다. AWS 인프라는 **Terraform 스택 다섯 개**로 나눠 코드로 관리하고, 클러스터 안의 앱과 정책은 **Argo CD GitOps**로 관리합니다. 모든 변경은 PR로 하고, 다른 사람이 승인해 병합하면 CI가 **GitHub OIDC**로 역할을 받아 자동으로 적용합니다. 비용을 줄이기 위해 평일 아침에 자동으로 세우고 작업이 끝나면 모두 지웁니다.

> **English summary** — A two-person project that redesigns an on-premises Kubernetes platform for AWS. Terraform (five stacks with remote-state contracts) builds VPC, EKS with Karpenter, RDS and the account baseline. Argo CD deploys three business apps and the platform add-ons from this repository. Every change goes through a reviewed PR; CI applies it with keyless GitHub OIDC roles. The cluster is created every weekday morning and destroyed after work, which kept the total spend at about 15 USD.

## 구성

```mermaid
flowchart LR
  U[사용자<br/>허용 IP 2개] -->|HTTPS| ALB
  subgraph AWS[AWS 서울 리전]
    subgraph VPC[VPC 10.40.0.0/16 · AZ 3개]
      subgraph PUB[공개 서브넷]
        ALB[ALB<br/>ACM TLS · Cognito MFA]
        NAT[NAT 게이트웨이]
      end
      subgraph PRIV[사설 서브넷]
        EKS[EKS<br/>관리형 노드 + Karpenter]
        APPS[NetBox · GLPI · n8n]
        PLAT[Argo CD · Kyverno<br/>External Secrets · LBC]
      end
      subgraph DB[DB 서브넷]
        RDS[(RDS PostgreSQL 17<br/>RDS MariaDB 11.8)]
      end
    end
    SM[Secrets Manager · KMS]
    ECR[ECR pull-through 캐시]
    SEC[CloudTrail · GuardDuty<br/>CloudWatch 경보 → SNS → Slack]
  end
  GH[GitHub<br/>PR · Actions] -->|OIDC| AWS
  ALB --> APPS
  APPS -->|TLS| RDS
  PLAT --> SM
  EKS --> ECR
  PLAT -->|NAT 경유| GH
```

사용자의 요청은 ALB 보안 그룹에서 허용 IP인지 확인받고, ACM 인증서로 TLS 연결을 맺은 뒤, Cognito MFA 로그인을 거쳐야 앱 파드에 닿습니다. ALB에서 앱 파드(NetBox · GLPI · n8n)까지의 구간과 n8n이 클러스터 안에서 NetBox · GLPI를 부르는 구간도 TLS 1.3으로 암호화합니다(#245). 앱 파드는 뜰 때마다 자체 서명 인증서를 만들어 메모리에만 두고, ALB와 n8n은 그 인증서를 검증하지 않으므로 이 구간 TLS는 도청을 막는 암호화이고 파드를 인증하지는 않습니다. 클러스터 안은 네임스페이스마다 기본 거부 NetworkPolicy 위에 필요한 흐름만 열고, 앱은 TLS로 RDS에 접속합니다. 파드의 AWS 권한은 EKS Pod Identity로 앱마다 따로 주고, 비밀 값은 External Secrets가 Secrets Manager에서 가져옵니다.

## 핵심 설계 결정

**스택을 다섯 개로 나눴습니다.** `00-foundation`(계정 기반 · 신원 · 보안), `10-network`, `20-cluster`, `30-data`, `25-addons`(Argo CD)가 각자 상태 파일을 갖고, 스택 사이의 값은 `terraform_remote_state` 출력으로만 주고받습니다. 한 스택의 실수가 다른 스택에 번지지 않고, 상시 자원과 매일 지우는 자원을 나눠 관리할 수 있습니다.

**입구에서 위치와 사람을 모두 확인합니다.** ALB가 출처 IP(보안 그룹)와 사람(Cognito MFA)을 함께 확인하고, Kyverno가 모든 HTTPRoute에 로그인 필터를 요구합니다. 로그인 없는 경로는 GLPI Agent용 정확 일치 경로 두 개뿐이고, 그 경로도 출처 IP와 Basic 인증으로 좁혔습니다.

**키 없는 CI와 최소 권한을 씁니다.** GitHub Actions는 OIDC로 plan(읽기 전용) · apply 역할을 받고, apply 역할에는 CI 자신의 권한 · CloudTrail · GuardDuty를 바꿀 수 없게 명시적 거부를 붙였습니다. 사람은 MFA가 있는 IAM 사용자로 `aws login`을 써서 임시 자격 증명만 받습니다.

**매일 세우고 매일 지웁니다.** 아침에 `UP` 실행이 00 → 10 → 20 · 30 → 25 순서로 세우고, 작업이 끝나면 `DOWN` 실행이 25 → 30 · 20 → 10 순서로 지웁니다. 매일 밤 과금 자원이 남았는지 점검해 남아 있으면 이슈로 알립니다.

**업무 데이터는 하루를 넘기지 않습니다(#263).** 비용을 우선해 두 RDS를 `DOWN`에서 최종 스냅샷 없이 지우므로, 매일 `UP`은 빈 DB에서 시작합니다. NetBox의 VPC 대역 · IP는 `UP`의 수집 단계가 다시 채우지만, 사람이 넣은 데이터, GLPI 자산 기록, n8n 실행 기록은 다음 날 남지 않습니다. 남겨야 하는 날에는 지우기 전에 수동 스냅샷을 만들고, 다음 `UP`에서 `30-data` 변수 `snapshot_identifier`로 복원합니다. 데이터 보존은 운영 단계의 과제입니다. 매일 스냅샷을 만들고 자동으로 복원하면 데이터가 이어지는 이점이 있지만, 매일 도는 `UP` · `DOWN`에 실패 지점과 시간이 늘어나는 위험이 있어 쓰지 않습니다.

## 확인한 결과

- 비용은 12월 3일까지 약 15달러이고, 월 100달러 예산과 85% · 100% · 예측 100% 알림으로 감시합니다.
- GuardDuty 런타임 모니터링으로 시험용 C&C 도메인 질의를 실제로 탐지하고 Slack 알림까지 받는 것을 확인했습니다.
- netpol-analyzer로 설계의 허용 흐름과 실제 NetworkPolicy가 일치하는지 확인했고, eks-drill로 거부 시나리오 8가지를 시험했으며, Kubescape로 클러스터 설정을 점검합니다.
- 두 사람이 PR 130여 개와 이슈 100여 개로 작업했고, main 브랜치는 다른 사람의 승인과 검사 통과가 있어야 병합됩니다. 결정과 시험 기록은 모두 이 저장소의 이슈에 있습니다.

## 역할 분담

`kimeopeum77-ai`가 네트워크(`10-network`) · 클러스터(`20-cluster`) · 데이터(`30-data`)를 맡았고, `son-dy`가 계정 기반과 신원(`00-foundation`의 IAM · Cognito · GitHub OIDC), 클러스터 액세스 항목과 Pod Identity, Argo CD · External Secrets, CI 워크플로(`.github/`)를 맡았습니다. 리뷰는 서로의 PR을 승인하는 방식으로 했습니다.

## 디렉터리

`bootstrap/`은 Terraform 상태 버킷, `envs/dev/`는 스택 다섯 개, `gitops/`는 Argo CD가 배포하는 루트 Application · 플랫폼 · 정책 · 업무 앱, `.github/`는 plan · apply · 켜기 · 끄기 · 보안 검사 워크플로, `scripts/`는 점검 스크립트입니다.

---

아래부터는 운영 안내입니다.

## 운영 원칙

- 이 프로젝트 전용 AWS 계정 하나만 씁니다. 실행 전에 `aws sts get-caller-identity`로 계정을 확인합니다.
- 프로필은 코드에 적지 않습니다. 셸에서 `$env:AWS_PROFILE = "<프로필>"`로 고릅니다.
- 켜 두면 요금이 나가는 자원(EKS 컨트롤 플레인, NAT 게이트웨이, ALB, RDS)은 **쓸 때만 만들고 끝나면 `terraform destroy`** 합니다.
- 비밀 값(키 · 비밀번호)은 Git 밖의 Secrets Manager에 둡니다.

## 구조

상태 버킷 하나에 **스택마다 상태 파일을 따로** 둡니다. 스택은 따로 `init` · `plan` · `apply` 하므로, 한 스택의 실수가 다른 스택의 상태를 건드리지 않고, 두 사람이 서로 다른 스택을 동시에 작업할 수 있습니다(같은 스택은 `use_lockfile` 잠금으로 한 사람만).

| 디렉터리 | 상태 위치(key) | 담는 것 | 삭제 주기 |
| :-- | :-- | :-- | :-- |
| `bootstrap/` | `bootstrap/terraform.tfstate` | 상태 버킷 | 삭제하지 않음 |
| `envs/dev/00-foundation/` | `dev/foundation/terraform.tfstate` | Route 53 영역 · ACM · ECR · Cognito · KMS · Budgets · GitHub OIDC 역할 | 유지(거의 무료) |
| `envs/dev/10-network/` | `dev/network/terraform.tfstate` | VPC · 서브넷 · NAT · 엔드포인트 | 작업 뒤 삭제 |
| `envs/dev/20-cluster/` | `dev/cluster/terraform.tfstate` | EKS · 노드 그룹 · 애드온 · 액세스 항목 · Pod Identity 역할 | 작업 뒤 삭제 |
| `envs/dev/30-data/` | `dev/data/terraform.tfstate` | RDS(PostgreSQL · MariaDB) · DB 보안 그룹 | 작업 뒤 삭제 |
| `envs/dev/25-addons/` | `dev/addons/terraform.tfstate` | Argo CD · 프로젝트 3개 · 루트 Application(UP · DOWN 이 실행 중에만 EKS API 를 열어 함께 적용 · 삭제, #93 · #91) | 작업 뒤 삭제(맨 처음) |

- 적용은 00 → 10 → 20 → 30 → 25(25-addons는 클러스터 안이라 맨 마지막), 삭제는 역순입니다(25가 맨 처음). 스택 사이의 값은 `terraform_remote_state`로 읽습니다.
- 공통 백엔드 값은 `envs/dev/backend.hcl` 하나에 두고(Git 제외 — 버킷 이름에 계정 ID가 들어감), 상태 위치(key)는 스택마다 `versions.tf`에 고정합니다.
- 이 계정에서는 AWS Organizations · IAM Identity Center(조직 인스턴스) · Control Tower를 켜지 않습니다. 켜는 순간 무료 플랜 크레딧이 끝납니다.

비교 축: 같은 앱(NetBox)을 이 트랙(RDS)과 온프레미스(CNPG)에 올려 운영 방식의 차이를 기록합니다. 설계 근거는 nube_it `content/docs/k8s-aws/`입니다.

## 처음 한 번 (0단계)

```powershell
$env:AWS_PROFILE = "<개인 프로필>"
aws sts get-caller-identity          # 작업 계정이 맞는지 확인

# 1) 상태 버킷 — 계정에 한 번만
cd bootstrap
terraform init
terraform apply                      # 출력 state_bucket 값을 기억

# 2) 공통 백엔드 값 — 사람마다 한 번
cd ..\envs\dev
Copy-Item backend.hcl.example backend.hcl
# backend.hcl 의 bucket 을 state_bucket 값으로 바꾼다
```

## 스택 작업

```powershell
cd envs\dev\10-network               # 작업할 스택
terraform init -backend-config=../backend.hcl
terraform plan
terraform apply
```

## 매일 켜기 · 끄기 (#41)

10 · 20 · 30은 매일 켜고 작업이 끝나면 매일 지웁니다(00-foundation은 상시).

| 언제 | 동작 | 비고 |
|---|---|---|
| 아침 켜기 | Actions → `terraform-apply` → Run workflow(main), 입력 `UP` | 00 → 10 → **20 · 30 동시**(#151) plan → apply. plan에 destroy(교체 포함)가 있으면 그 스택에서 멈춤. 30-data는 20-cluster 출력을 읽지 않음(DB 출처 = 사설 서브넷 대역) |
| 켤 때(25-addons) | **`UP`이 30 다음에 함께 적용**(#93) — 실행 중에만 EKS API를 열고(러너 IP `/32` · 적용 역할 임시 액세스 항목) 끝나면 되돌림. 그 전에 **입구 점검**(#248, `.github/scripts/ingress-check.sh`) — LBC 웹훅 인증서 일치, Gateway · TargetGroupBinding 이 HTTPRoute 수만큼 준비될 때까지(최대 20분) 기다리고, 안 되면 실패 경보. 이어서 **NetBox 수집**(#254, `.github/scripts/netbox-vpc-sync.sh`) — VPC 대역 · 사설 IP 를 NetBox 에 넣음(실패해도 UP 은 성공, 요약 표에 ❌) | Argo CD · 루트 Application. 로컬에서 직접 할 때는 `envs/dev/25-addons/README.md` |
| 끌 때(25-addons) | **`DOWN`이 맨 앞에서 함께 정리**(#93) — 임시 허용 → 설계 8.3 1항(루트 자동 동기화 끄기 → 하위 Application 단계별 삭제 · AWS 쪽 0개 확인) → `25-addons` destroy | 8.3 1항이 멈추면 30 · 20 · 10도 지우지 않음(사람이 확인, 가이드 19.7) |
| 작업 뒤 끄기 | Actions → `emergency-down` → Run workflow(main), 입력 `DOWN` | **30 · 20 동시** → 10 삭제(#151). 그 전에 PVC 삭제(20-cluster README) |

- **PR 병합(push)으로는 지워진 스택을 만들지 않습니다.** 병합 때는 00-foundation과, 바뀐 스택 중 **켜져 있는 것만** 맞춥니다. 지워진 스택은 「⏭️ 지워진 상태 — 건너뜀」으로 남고 다음 아침 켜기 때 반영됩니다.
- 수동 실행에서 destroy 때문에 멈췄다면: 의도한 삭제 · 교체인지 확인하고, 의도한 것이면 스택이 켜져 있을 때 PR 병합(push)으로 적용합니다.
- **20 · 30 스택 PR의 병합 시점(#34)**: 20 · 30의 plan은 10-network 출력을 읽어서, 10-network가 지워진 시간(작업 뒤)에는 plan과 `gate`가 실패합니다. 리뷰 · 승인은 언제든 해 두고, **다음 아침 켜기(`UP`) 뒤 PR의 Checks 탭에서 「Re-run failed jobs」**(실패한 plan과 `gate`가 함께 다시 돎) → 통과하면 병합합니다.
- 수동 실행은 plan이 통과해도 apply에서 실패할 수 있습니다(예: #59). 실행 요약을 매번 확인합니다.
- **`DOWN`을 누른 뒤 끝날 때까지 병합하지 않습니다(#86).** `emergency-down`과 병합(push)의 `terraform-apply`는 concurrency 그룹이 달라 서로 기다리지 않습니다. 켜져 있는 스택을 바꾸는 병합이 겹치면 상태 잠금을 두고 겨루거나, 지우는 중인 스택을 다시 맞출 수 있습니다(2026-11-27 #71 병합이 DOWN과 겹침, #74). 끄기 요약이 끝난 것을 보고 병합합니다.
- **25-addons는 `DOWN`이 먼저 정리합니다(#93, 개발 환경 한정).** 맨 앞에서 25-addons 상태를 읽어 자원이 있으면, 실행 중에만 EKS API를 열고(`.github/scripts/eks-temp-access.sh`) 설계 8.3 1항을 자동으로 한 뒤(`.github/scripts/addons-down.sh`) 25-addons를 destroy합니다. 클러스터가 만든 자원(ALB · EBS · Karpenter EC2)은 클러스터 안 컨트롤러가 지워야 하기 때문입니다.
  - **하위 Application에는 삭제 단계 라벨 `aws-lab/down-stage`가 있어야 합니다** — `"1"` 업무 앱, `"2"` Gateway · NodePool, `"3"` 컨트롤러 · `base`(네임스페이스 — 지우면 그 안의 모든 것이 함께 지워지므로 마지막). 라벨이 없는 하위 Application이 있으면 순서를 알 수 없으므로 아무것도 지우지 않고 멈춥니다.
  - 컨트롤러(3단계)를 지우기 전에 클러스터 태그가 붙은 ALB · Karpenter EC2 · EBS가 0개인지 확인하고, 10분을 기다려도 남으면 멈춥니다.
  - 임시 허용은 마지막 단계가 `always()`로 되돌립니다. 운영 단계에서는 이 경로를 지우고 사람이 하는 방식으로 되돌립니다(#93 「되돌리는 조건」).

## PR 병합에 필요한 검사 (#34)

룰셋 `main-protect`가 병합 전에 두 검사의 통과를 요구합니다. 두 워크플로는 경로와 관계없이 모든 PR에서 돕니다.

| 필수 검사 | 워크플로 | 통과 조건 |
|---|---|---|
| `gate` | `terraform-plan` | fmt 성공, 바뀐 스택이 없거나 바뀐 스택의 plan이 모두 성공(스택이 바뀐 포크 PR은 plan을 건너뛰므로 실패) |
| `trivy config` | `security-scan` | HIGH · CRITICAL 설정 경고 없음 |

룰셋 설정(코드에 남지 않으므로 바꾸면 #34에 기록):

| 설정 | 값 | 이유 |
|---|---|---|
| 필수 검사의 출처 | **GitHub Actions** | 출처를 정하지 않으면 쓰기 권한 토큰이 API로 같은 이름(`gate`)의 성공 상태를 만들어 흉내 낼 수 있음 |
| Require branches to be up to date before merging | **끔** | 켜면 병합마다 다른 PR을 모두 최신화 · 재plan해야 하고, 20 · 30 PR은 10-network가 켜져 있을 때만 통과해 번거로움. 병합 뒤 자동 apply가 다시 plan하므로 안전은 줄지 않음 |

- **필수 검사는 병합만 막습니다.** `emergency-down`(끄기)과 아침 켜기(`UP`)는 수동 실행이라 검사와 관계없이 돕니다. 비상시 끄기는 막히지 않습니다.
- `security-scan`의 **`gitops check`**(#242)는 gitops 차트를 가짜 값으로 렌더링해 두 가지를 검사합니다. kubeconform은 쿠버네티스와 CRD 스키마에 맞지 않는 필드를 잡고, `kyverno test`는 `tests/kyverno`의 예제로 정책 9개 중 8개가 막아야 할 것을 막고 통과시킬 것을 통과시키는지 확인합니다. 정책 식을 고치다 거부가 풀리면 이 검사가 실패합니다. 아직 필수 검사는 아니며, 결과를 보고 #34에서 정합니다.
- `security-scan`의 **`zizmor`**(워크플로 검사, #87)는 아직 필수 검사가 아닙니다. 결과를 보고 #34에서 정합니다. 경고 줄은 PR 「Files changed」와 Security → Code scanning(분류 `zizmor`)에 보입니다.
- **비상 우회**(검사가 고장 나 꼭 병합해야 할 때): 저장소 관리자가 Settings → Rules → `main-protect`를 잠시 **Disabled** → 병합 → 바로 다시 **Active**. 룰셋을 끈 일은 **그때마다 이슈에 기록**합니다(언제 · 왜 · 어느 PR). 룰셋 bypass 허용자는 두지 않습니다(각자 자기 PR을 승인 없이 병합할 수 있게 되므로).

### Dependabot PR (#87)

`.github/dependabot.yml`이 매주 월요일 09:00(서울) 워크플로 액션의 새 판을 **PR 하나로 묶어** 엽니다. 새 판이 나온 뒤 **7일 기다린 판만** 올립니다(탈취된 판이 바로 들어오지 않게).

- 확인할 것: 바뀐 액션의 릴리스 노트, SHA 옆 `# v판` 주석, `zizmor` 결과.
- Dependabot이 연 PR은 Actions Secrets · OIDC를 받지 못해 `terraform-plan`이 실패할 수 있습니다(`terraform-plan.yml`이 바뀌면 모든 스택을 plan). 그러면 한 사람이 그 브랜치에 빈 커밋을 push해 사람 실행으로 다시 돌리고, **다른 사람이 승인**합니다.
- `trivy config` · `zizmor`가 **설치 단계**(`curl: (22) … error: 618`)에서 실패하면 검사 결과가 아니라 GitHub 릴리스 내려받기의 일시 오류입니다. 워크플로가 4번까지 다시 시도하고, 그래도 실패하면 Actions 화면에서 **Re-run failed jobs**를 누릅니다(빈 커밋 필요 없음). Dependabot PR과는 관계없습니다(#87, 2026-12-01 확인).

```bash
gh pr checkout <PR 번호>
git commit --allow-empty -m "ci: 사람 실행으로 plan 다시 돌림"
git push
```

## CI로 적용되지 않는 변경 (#40)

CI 역할에는 명시적 거부가 붙어 있습니다(`00-foundation/ci-deny.tf`). 아래를 바꾸는 PR은 병합 뒤 자동 apply가 **`AccessDenied`로 실패**하므로, 병합한 뒤 **사람이 로컬에서 `00-foundation`을 apply**합니다.

| 바꾸는 것 | 파일 |
|---|---|
| plan · apply 역할(신뢰 정책 · 인라인 정책 · 정책 연결 · 삭제), OIDC 공급자 | `github-oidc.tf` |
| 거부 문장 자체 | `ci-deny.tf` |
| CloudTrail 추적 설정 · 중지 · 삭제 | `cloudtrail.tf` |
| GuardDuty 탐지기 · 기능 켜고 끄기 | `guardduty.tf` |

- PR 본문에 「사람 apply 필요」를 적어 두고, 병합한 사람이 바로 로컬에서 apply합니다.
- 자동 apply가 실패해도 그 스택의 나머지 변경은 사람이 apply할 때 함께 적용됩니다.
- PR plan(plan 역할)은 SSM 파라미터 값 · Secrets Manager 값을 읽지 못합니다. 비밀 값을 읽는 Terraform 자원(`aws_secretsmanager_secret_version` 데이터 등)을 더하면 PR plan이 실패합니다.

## 경보 메일 구독 (팀 그룹 메일 하나)

`00-foundation`이 만든 SNS 주제 `aws-lab-alerts`로 CloudWatch 경보 · Budgets 알림 · 감시 규칙(#44)이 옵니다. **팀 그룹 메일 하나**가 이 주제를 구독해 두 사람이 함께 받습니다(2026-12-02 「인증이 있어야 해지」로 다시 구독함). 메일 주소는 공개 저장소에 둘 수 없어 구독은 Terraform 밖에서 만듭니다(#26).

CloudWatch 경보(#187) — ALARM 으로 바뀔 때만 옵니다(OK 복귀는 안 옴). 상태는 `aws cloudwatch describe-alarms --alarm-name-prefix aws-lab- --query "MetricAlarms[].[AlarmName,StateValue]" --output table`.

| 경보 | 스택 | 조건 |
| :-- | :-- | :-- |
| `<DB 식별자>-cpu-high`(`aws-lab-dev-pg` · `aws-lab-dev-maria`) | `30-data/alarms.tf` | CPU 평균 > 80%, 15분 연속 |
| `<DB 식별자>-storage-low`(`aws-lab-dev-pg` · `aws-lab-dev-maria`) | `30-data/alarms.tf` | 남은 저장 공간 < 2 GiB |
| `aws-lab-alert-summary-errors` | `00-foundation/alert-summary.tf` | 경보 요약 Lambda 실패 ≥ 1(5분) |
| `aws-lab-alb-elb-5xx` | `00-foundation/alb-slo.tf` | ALB 가 직접 돌려준 5xx ≥ 5(5분) — 대상 없음 · 모두 비정상(#244) |
| `aws-lab-alb-target-5xx` | `00-foundation/alb-slo.tf` | 앱(대상) 5xx ≥ 5, 10분 연속(#244) |
| `aws-lab-alb-slow` | `00-foundation/alb-slo.tf` | 대상 응답 시간 최댓값 > 2초, 15분 연속 — 임시 기준(#244) |

ALB 경보 세 개는 ALB 이름 없이 Metrics Insights 쿼리(`SCHEMA("AWS/ApplicationELB", LoadBalancer)`)로 계정의 ALB 를 합쳐 봅니다. ALB 가 매일 새로 만들어져도 경보는 그대로 동작하고, 밤이나 요청이 없을 때는 데이터가 없어 OK 로 남습니다. 요청이 적어 비율(성공률)은 경보로 쓰지 않고 건수로 판정합니다.

경보가 울리면 CloudWatch 대시보드 `aws-lab`(`00-foundation/observability.tf`, #244)을 엽니다. 위에서 아래로 입구(ALB 요청 수 · 5xx · 성공률 · 응답 시간 p95 · 대상 그룹별 정상 대상 수), 클러스터(노드 · 네임스페이스별 CPU · 메모리, 파드 재시작 수), DB(RDS CPU · 연결 수 · 남은 저장 공간) 순서로 놓여 있어 바깥에서 안으로 좁혀 갈 수 있습니다. ALB 위젯은 이름 없이 검색 식으로 찾으므로 매일 새로 만들어지는 ALB를 그대로 보여 줍니다. 원인이 앱 쪽으로 보이면 CloudWatch Logs Insights의 저장 쿼리 `aws-lab/` 폴더를 씁니다. 「앱 HTTP 4xx · 5xx」는 NetBox · GLPI 접근 로그를 상태 코드별로 세고, 「앱 5xx 줄」은 실제 요청 줄을, 「앱 오류 줄」은 네임스페이스별 오류 · 예외 줄 수를 보여 줍니다. 「NetworkPolicy 거부 판정」은 판정 기록 스위치(#102)를 켠 날에만 결과가 있고, 실행할 때 로그 그룹 `/aws/eks/aws-lab-dev/cluster`를 직접 고릅니다.

그룹 메일을 바꾸거나 구독이 지워졌을 때만 아래를 다시 합니다. **주제 두 개(`aws-lab-alerts` · `aws-lab-alerts-summary`)에 각각** 합니다.

⚠️ **확인 메일의 Confirm 링크를 누르지 않습니다.** 링크로 확인한 구독은 메일 아래 **해지 링크로 로그인 없이 해지**됩니다 — 2026-12-02 두 주제의 구독이 이렇게 모두 해지되어 메일이 오지 않았습니다(그룹 구성원이 누르거나 메일 보안 검사기가 링크를 자동으로 열 수 있음, CloudTrail 에도 남지 않음, #187). 대신 CLI 로 확인하면서 **「인증이 있어야 해지」**(`--authenticate-on-unsubscribe true`)를 켭니다 — 그 뒤로는 AWS 권한이 있는 사람만 해지할 수 있습니다.

```powershell
$t = aws sns list-topics --query "Topics[?ends_with(TopicArn, ':aws-lab-alerts')].TopicArn" --output text   # 요약 주제는 ':aws-lab-alerts-summary'
$t                                                    # 고른 주제 이름으로 끝나는지 확인
$m = Read-Host "그룹 메일 주소"                         # 명령 기록에 남기지 않음
aws sns subscribe --topic-arn $t --protocol email --notification-endpoint $m
# 그룹 메일로 온 「AWS Notification - Subscription Confirmation」의 Confirm 링크는 누르지 말고,
# 링크 주소를 복사해 그 안의 Token= 뒤 값만 꺼낸다(다음 & 앞까지).
$token = Read-Host "Token 값"
aws sns confirm-subscription --topic-arn $t --token $token --authenticate-on-unsubscribe true
```

- 확인(두 주제 모두): `PendingConfirmation` 이 `false`, `ConfirmationWasAuthenticated` 가 `true` 여야 합니다.

  ```powershell
  foreach ($n in 'aws-lab-alerts','aws-lab-alerts-summary') {
    $t = aws sns list-topics --query "Topics[?ends_with(TopicArn, ':$n')].TopicArn" --output text
    $s = aws sns list-subscriptions-by-topic --topic-arn $t --query "Subscriptions[?Protocol=='email'].SubscriptionArn | [0]" --output text
    "$n : " + (aws sns get-subscription-attributes --subscription-arn $s --query "Attributes.[PendingConfirmation,ConfirmationWasAuthenticated]" --output text)
  }
  ```

- Confirm 링크를 먼저 눌렀다면(또는 보안 검사기가 열어 이미 확인됐다면) `confirm-subscription` 이 거절됩니다 — 구독을 지우고(`aws sns unsubscribe --subscription-arn …`) 처음부터 다시 합니다.
- 콘솔 구독 목록에서 ID 칸이 「삭제됨」이면 해지된 구독입니다(상태 칸에는 이전 값 「확인됨」이 남아 보일 수 있음).
- 해지가 필요할 때는 AWS 권한으로 `aws sns unsubscribe --subscription-arn …`.

**경보 요약(#173)** — 주제 `aws-lab-alerts-summary`도 같은 그룹 메일로 위 절차를 한 번 합니다. 경보마다 Lambda `aws-lab-alert-summary`가 Claude로 만든 한국어 설명이 `[요약] …` 제목으로 옵니다. 원문 메일은 지금처럼 `aws-lab-alerts`로 따로 옵니다.

- 요약은 **설명까지만**입니다. 심각도 · 대응 판단은 원문 메일을 기준으로 합니다(경보 안의 문자열로 요약이 조작될 수 있음).
- 바깥(Anthropic)으로는 경보 종류별 허용 목록의 필드만 가려서 보냅니다. 계정 ID · IAM 사용자 이름 · IP · 액세스 키 ID는 보내지 않습니다.
- 목록에 없는 종류는 `[요약] 알 수 없는 경보 — 원문 참고`, Anthropic 호출이 실패하면 `[요약 실패] …`(가린 필드만)로 옵니다.
- 키는 `aws-lab/n8n/n8n/anthropic-api-key`(아래 「n8n 비밀」). API 요금은 AWS 크레딧이 아니라 Anthropic 계정 청구 — Anthropic 콘솔 월 한도를 걸어 둡니다.
- 이 주제에는 Lambda 역할만 발행할 수 있습니다(가짜 요약 방지). 시험은 `aws-lab-alerts`에 발행합니다.
- 단위 시험(네트워크 없음): `py -I -m unittest discover -s envs/dev/00-foundation/lambda/alert_summary -v`

**Slack으로도 받기(#182)** — 요약 메일을 보낸 **뒤에** 같은 내용이 Slack 경보 채널로도 갑니다. Slack이 실패해도 메일은 이미 나간 상태이고, Lambda 로그에 `slack failed(상태 코드)`만 남습니다. Webhook URL은 빈 비밀 `aws-lab-alerts/slack-webhook-url`에 사람이 넣습니다(비어 있으면 Slack만 건너뜀).

**Webhook URL 자체가 비밀입니다** — 아는 사람은 누구나 그 채널에 글을 쓸 수 있습니다(가짜 경보). 저장소 · 이슈 · 메신저에 붙이지 않고, 입력은 화면 · 명령 기록에 남기지 않습니다:

```powershell
$s = Read-Host "Slack Webhook URL" -AsSecureString          # 붙여 넣어도 화면에 보이지 않음
$f = New-TemporaryFile
[Net.NetworkCredential]::new('', $s).Password | Set-Content -NoNewline -Encoding ascii $f
aws secretsmanager put-secret-value --secret-id aws-lab-alerts/slack-webhook-url --secret-string "file://$f" --query VersionId --output text
Remove-Item $f; Remove-Variable s
```

- `https://hooks.slack.com/services/`로 시작하는 값만 씁니다. 다른 주소면 Lambda가 보내지 않고 `slack url invalid`만 남깁니다(요약이 다른 곳으로 새지 않게).
- 이 비밀은 `aws-lab/` 접두어 밖에 있어 External Secrets(클러스터)는 읽지 못하고, 경보 요약 Lambda 역할만 읽습니다.
- 본문은 Slack 이스케이프(`&` `<` `>`)를 거쳐 링크 · `@channel` 같은 호출이 그냥 글자로 보이고, 미리보기는 꺼져 있습니다.
- URL이 새면 Slack 앱 설정에서 Webhook을 지우고 새로 만든 뒤 다시 넣습니다. 5분 안에(캐시) 또는 옛 URL이 거부되는 즉시 새 값을 씁니다.
- 들어갔는지 확인(값을 읽지 않음): `aws secretsmanager describe-secret --secret-id aws-lab-alerts/slack-webhook-url --query "length(VersionIdsToStages)"` → `1` 이상

**주제별 채널(#203)** — 같은 비밀 하나에 JSON으로 Webhook 여러 개를 넣으면 경보 종류에 따라 채널이 나뉩니다. 비밀을 늘리지 않으므로 Terraform · IAM은 그대로이고, URL 한 줄만 넣어 두면 지금처럼 한 채널로 갑니다.

| 키 | 받는 경보 |
| :-- | :-- |
| `security` | CloudTrail API 호출 · 콘솔 로그인 · GuardDuty · Access Analyzer · ECR 이미지 스캔 |
| `cost` | AWS Budgets · 야간 점검 남은 과금 자원(#203) |
| `ops` | CloudWatch 경보(RDS · Lambda 오류) · CI 실패(UP · DOWN · apply) · RDS 이벤트 · AWS Health(#203), 허용 목록 밖의 알 수 없는 경보, 그리고 키가 없거나 빈 주제 전부 |

- CI 실패 경보에는 실행 기록 링크가 붙습니다(이 저장소 주소 형식일 때만, Claude 에는 보내지 않음). 보내는 쪽(#203):
  - RDS 이벤트 · AWS Health — EventBridge 규칙(`00-foundation/aws-events.tf`, 아래 감시 규칙 표)
  - CI 실패 — `terraform-apply`(병합 apply · 수동 UP) · `emergency-down` 이 실패하면 마지막 단계가 `.github/scripts/notify-alert.sh ci-failure` 로 발행. 입력이 틀린 수동 실행은 알리지 않음
  - 야간 점검 남은 자원 — 점검 Lambda(`00-foundation/nightly-check.tf`)가 종류 · 개수만 발행(#250)
  - 메시지 모양 확인: `notify-alert.sh <종류> --dry-run`(발행 안 함)

- 요약이 실패한 경보도 원래 주제 채널로 갑니다(보안 경보는 요약이 안 돼도 보안 채널에서 봐야 하므로).
- `ops`가 없고 해당 주제도 없으면 Slack만 건너뜁니다. 메일은 주제와 관계없이 그룹 메일 하나로 갑니다.
- Slack 쪽: 채널을 만들고 → Slack 앱 `aws-lab-alert-summary`의 **Incoming Webhooks → Add New Webhook** 에서 채널마다 하나씩 만듭니다.

```powershell
$h = [ordered]@{}
foreach ($k in 'security','cost','ops') {
  $s = Read-Host "$k Webhook URL (없으면 Enter)" -AsSecureString
  $v = [Net.NetworkCredential]::new('', $s).Password
  if ($v) { $h[$k] = $v.Trim() }
}
$f = New-TemporaryFile
$h | ConvertTo-Json -Compress | Set-Content -NoNewline -Encoding ascii $f
aws secretsmanager put-secret-value --secret-id aws-lab-alerts/slack-webhook-url --secret-string "file://$f" --query VersionId --output text
Remove-Item $f; Remove-Variable h, s, v
```

- 확인: Lambda 로그의 `{"slack": "ok", "topic": "security", ...}` — 주제와 결과만 남고 URL은 남지 않습니다. JSON이 깨졌으면 `slack url invalid`입니다.

**경보 그래프(#209)** — CloudWatch 경보(RDS CPU · 저장 공간, 요약 Lambda 오류)는 `aws-lab-alarm-graphs` 주제에도 보내고, **Amazon Q Developer in chat applications**(옛 AWS Chatbot)가 지표 그래프 그림과 함께 운영 채널에 올립니다. 요약 글(위)과 그래프가 같은 채널에 나란히 옵니다. 보안 · 비용 경보는 이 경로로 가지 않습니다. 추가 요금 없음.

처음 한 번, PR 병합 **전에** 사람이 합니다(값이 없으면 00-foundation plan 이 「No value for required variable」로 멈춥니다):

1. AWS 콘솔 → **Amazon Q Developer in chat applications** → **Configure new client** → **Slack** → 워크스페이스 승인.
2. 비공개 채널이면 그 채널에서 `/invite @Amazon Q`.
3. 워크스페이스 ID(`T…`)와 운영 채널 ID(`C…`, 채널 이름 클릭 → 맨 아래)를 GitHub Secrets 와 로컬 파일에 넣습니다. **공개 저장소 · 이슈에는 적지 않습니다.**

```powershell
gh secret set TF_VAR_SLACK_TEAM_ID -R NUBE-AWS/aws-lab            # 붙여 넣기 — 화면에 남지 않음
gh secret set TF_VAR_SLACK_GRAPH_CHANNEL_ID -R NUBE-AWS/aws-lab
# 로컬 apply 용(Git 제외 *.auto.tfvars)
@"
slack_team_id          = "T..."
slack_graph_channel_id = "C..."
"@ | Set-Content envs\dev\00-foundation\slack.auto.tfvars -Encoding ascii   # T... · C... 를 실제 값으로
```

- 시험(병합 · apply 뒤): `aws cloudwatch set-alarm-state --alarm-name aws-lab-alert-summary-errors --state-value ALARM --state-reason "그래프 시험(#209)"` → 운영 채널에 그래프 카드 + 요약 글. 경보는 다음 평가(5분)에 OK 로 돌아갑니다.
- 채널 역할 `aws-lab-chatbot` 은 CloudWatch 읽기만, 가드레일 `CloudWatchReadOnlyAccess`(비우면 AdministratorAccess 가 기본이라 반드시 지정), Slack 에서 명령을 실행하려면 각자 역할이 필요합니다(`user_authorization_required`).
- Chatbot API 는 서울 리전에 없어 채널 설정만 us-west-2 provider 로 만듭니다(주제는 서울).

## 앱 비밀 값 넣기 (#80)

`00-foundation/app-secrets.tf`는 업무 앱의 비밀을 **값 없이** 만듭니다(이름만). 값은 Terraform 밖에서 넣습니다 — Terraform으로 넣으면 상태 파일에 평문으로 남습니다.

| 비밀 | 값을 넣는 주체 |
|---|---|
| `aws-lab/netbox/netbox/secret-key` | 사람이 **한 번**(아래 절차). 클러스터를 다시 세워도 값은 그대로 |
| `aws-lab/netbox/netbox/db` | `platform-jobs/db-account` Job(gitops 단계) — 사람이 넣지 않음 |
| `aws-lab/glpi/glpi/db` | `platform-jobs/db-account` Job(gitops 단계) — 사람이 넣지 않음 |
| `aws-lab/glpi/glpi/admin` | 사람이 **한 번**(아래 「GLPI 관리자 비밀번호」). GLPI 기본 관리자 `glpi`의 비밀번호 — 매일 새로 설치된 뒤 이 값으로 바뀜(#148) |
| `aws-lab/n8n/n8n/db` | `platform-jobs/db-account` Job(gitops 단계) — 사람이 넣지 않음 |
| `aws-lab/n8n/n8n/encryption-key` | 사람이 **한 번**, **다시 넣지 않음**(아래 「n8n 비밀」) — 저장된 자격 증명을 암호화하는 키 |
| `aws-lab/n8n/n8n/owner` | 사람이 한 번(바꿀 수 있음, 아래 「n8n 비밀」) — 소유자 이메일 + bcrypt 해시(JSON) |
| `aws-lab/n8n/n8n/anthropic-api-key` | 사람이 한 번(바꿀 수 있음, 아래 「n8n 비밀」) — Claude API 키. n8n · 경보 요약 Lambda(#173)가 함께 씀 |
| `aws-lab/n8n/n8n/netbox-token` | 사람이 한 번(바꿀 수 있음, 아래 「n8n 비밀」) — n8n 의 NetBox 품질 점검용 읽기 토큰(#254). UP 의 NetBox 수집이 매번 NetBox 에 등록 |

`secret-key` 넣기 — 무작위 값을 임시 파일로만 다뤄 화면 · 명령 기록에 남기지 않습니다:

```powershell
$f = New-TemporaryFile
$b = New-Object byte[] 48
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
[Convert]::ToBase64String($b) | Set-Content -NoNewline -Encoding ascii $f   # 64자(NetBox 요구 50자 이상)
aws secretsmanager put-secret-value --secret-id aws-lab/netbox/netbox/secret-key --secret-string "file://$f" --query VersionId --output text
Remove-Item $f
```

- `--query VersionId`: 출력에 ARN(계정 ID 포함)이 나오지 않게 합니다.
- **다시 넣지 않습니다.** 값이 바뀌면 NetBox 세션 · 서명이 모두 무효가 됩니다. 들어갔는지는 값을 읽지 않고 확인합니다:
  `aws secretsmanager describe-secret --secret-id aws-lab/netbox/netbox/secret-key --query "length(VersionIdsToStages)"` → `1`

### GLPI 관리자 비밀번호 (#148)

GLPI는 새로 설치할 때마다 **알려진 비밀번호의 기본 계정 4개**(`glpi/glpi` · `tech/tech` · `normal/normal` · `post-only/postonly`)를 만들고, 이 환경은 매일 새로 설치합니다. 기동 뒤 gitops 쪽 작업이 `glpi`의 비밀번호를 이 비밀 값으로 바꾸고 나머지 3개를 끕니다. 그래서 값이 비어 있으면 그 작업이 실패해야 하며, 기본 비밀번호가 남은 채로 열리면 안 됩니다.

사람이 이 비밀번호로 로그인하므로 **버리는 무작위 값이 아니라 비밀번호 관리자에 보관한 값**을 넣습니다. 입력은 화면 · 명령 기록에 남기지 않습니다:

```powershell
$s = Read-Host "GLPI glpi 비밀번호" -AsSecureString          # 입력이 화면에 보이지 않음
$f = New-TemporaryFile
[Net.NetworkCredential]::new('', $s).Password | Set-Content -NoNewline -Encoding utf8NoBOM $f
aws secretsmanager put-secret-value --secret-id aws-lab/glpi/glpi/admin --secret-string "file://$f" --query VersionId --output text
Remove-Item $f; Remove-Variable s
```

- PowerShell 5.1이면 `-Encoding utf8NoBOM` 대신 `-Encoding ascii`(영문 · 숫자 · 기호만 쓰는 비밀번호일 때).
- 길이 16자 이상 권장. 두 사람이 같은 값을 알아야 하면 비밀번호 관리자로 나눕니다(이슈 · 메신저에 붙이지 않음).
- 바꾸고 싶으면 다시 넣어도 됩니다 — 다음 새 설치(다음 UP) 때부터 새 값이 적용됩니다.
- 들어갔는지 확인(값을 읽지 않음): `aws secretsmanager describe-secret --secret-id aws-lab/glpi/glpi/admin --query "length(VersionIdsToStages)"` → `1` 이상

### GLPI Agent 인벤토리 인증 (#222)

PC 의 GLPI Agent 가 인벤토리를 보낼 때 쓰는 **Basic 인증** 값입니다. GLPI 는 매일 새로 설치되므로 기동 때 이 값으로 인벤토리를 켜고 인증을 설정합니다. **비어 있으면 인벤토리를 켜지 않을 뿐 GLPI 는 정상 기동합니다.** 같은 로그인 · 비밀번호를 PC 의 GLPI Agent 설정에 넣습니다.

```powershell
$login = "glpi-agent"                                          # 사람 계정과 겹치지 않는 이름
$s = Read-Host "GLPI Agent 비밀번호" -AsSecureString           # 입력이 화면에 보이지 않음
$f = New-TemporaryFile
@{ login = $login; password = [Net.NetworkCredential]::new('', $s).Password } | ConvertTo-Json -Compress | Set-Content -NoNewline -Encoding utf8NoBOM $f
aws secretsmanager put-secret-value --secret-id aws-lab/glpi/glpi/agent --secret-string "file://$f" --query VersionId --output text
Remove-Item $f; Remove-Variable s
```

- 비밀번호는 무작위 24자 이상 권장(사람이 로그인하는 값이 아님 — 비밀번호 관리자에 보관하고 Agent 설정에만 씀).
- 값을 바꾸면 다음 GLPI 기동(다음 UP 또는 파드 재시작)부터 적용되고, PC 의 Agent 설정도 같이 바꿔야 합니다.

### GLPI Agent 설치 · 자동 수집 (#222)

비밀 `aws-lab/glpi/glpi/agent` 에 값이 들어 있으면 GLPI 가 기동 때 인벤토리를 켜고 Basic 인증을 건다(`gitops/apps/glpi/files/start.sh` 4단계). 에이전트는 **Cognito 없이 받는 경로 두 개**(`/Inventory` · `/front/inventory.php`)로만 보낸다 — 나머지 GLPI 화면은 그대로 Cognito.

PC(관리자 PowerShell, ALB 허용 주소(/32) 안에서) — GLPI Agent MSI(github.com/glpi-project/glpi-agent 릴리스):

```powershell
$s = Read-Host "GLPI Agent 비밀번호(비밀과 같은 값)" -AsSecureString
$pw = [Net.NetworkCredential]::new('', $s).Password
msiexec /i GLPI-Agent-x64.msi /quiet SERVER="https://glpi.aws.nube.it.kr/front/inventory.php" USER="glpi-agent" PASSWORD="$pw" EXECMODE=1 RUNNOW=1
Remove-Variable s, pw
```

- `EXECMODE=1` = Windows 서비스(주기 전송), `RUNNOW=1` = 설치 직후 한 번 보냄. 비밀번호는 Agent 가 PC 레지스트리에 저장한다(Agent 방식) — 이 PC 전용 값으로 쓴다.
- 확인: GLPI(로그인) → 자산 → 컴퓨터에 PC 가 생긴다. GLPI DB 는 매일 새로 생기므로, 아침 UP 뒤 Agent 의 다음 전송 때 다시 들어온다.
- 거부 시험(병합 뒤): 인증 없이 `curl -X POST https://glpi.aws.nube.it.kr/front/inventory.php` → 401, 틀린 비밀번호 → 401, 다른 경로(`/front/central.php`) → Cognito 302, 허용 주소 밖 → 연결 안 됨(ALB 보안 그룹).

### n8n 비밀 (#167)

**`encryption-key`** — n8n이 저장하는 다른 서비스 자격 증명(API 키 등)을 암호화하는 상위 키입니다. 무작위 값을 **한 번** 넣고 **다시 넣지 않습니다**(바꾸면 저장된 자격 증명을 풀 수 없고, n8n이 기동에 실패할 수 있음). 절차는 위 `secret-key`와 같습니다:

```powershell
$f = New-TemporaryFile
$b = New-Object byte[] 32
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
[Convert]::ToBase64String($b) | Set-Content -NoNewline -Encoding ascii $f
aws secretsmanager put-secret-value --secret-id aws-lab/n8n/n8n/encryption-key --secret-string "file://$f" --query VersionId --output text
Remove-Item $f
```

**`owner`** — n8n이 매일 기동할 때 소유자 계정을 이 값으로 덮어씁니다(`N8N_INSTANCE_OWNER_EMAIL` · `_PASSWORD_HASH`). 값은 JSON `{"email": "...", "password_hash": "<bcrypt>"}`이고, **평문 비밀번호는 저장하지 않고 bcrypt 해시만** 넣습니다. 비밀번호는 비밀번호 관리자에 보관한 값을 쓰고, 이메일 · 비밀번호 모두 화면 · 명령 기록에 남기지 않습니다.

```powershell
$env:OWNER_EMAIL = Read-Host "n8n 소유자 이메일"; $env:WSLENV = 'OWNER_EMAIL'
$f = New-TemporaryFile
# WSL Ubuntu의 python3 + bcrypt로 해시. 비밀번호는 getpass가 화면에 보이지 않게 받음(명령줄 · 기록에 남지 않음)
wsl -d Ubuntu-24.04 -e python3 -c "import bcrypt,getpass,json,os; print(json.dumps({'email': os.environ['OWNER_EMAIL'], 'password_hash': bcrypt.hashpw(getpass.getpass('n8n owner password: ').encode(), bcrypt.gensalt(12)).decode()}), end='')" | Set-Content -NoNewline -Encoding ascii $f
aws secretsmanager put-secret-value --secret-id aws-lab/n8n/n8n/owner --secret-string "file://$f" --query VersionId --output text
Remove-Item $f; Remove-Item Env:OWNER_EMAIL, Env:WSLENV
```

- 해시 형식: n8n은 `$2a$` · `$2b$` · `$2y$`를 모두 받습니다(형식 검사 `^\$2[aby]\$\d{2}\$…`, 비교 라이브러리 bcryptjs 2.4.3 — n8n@2.49.9 소스 확인). 위 명령은 `$2b$12$…`(60자)를 만듭니다.
- WSL이 없으면 Python이 있는 다른 환경에서 같은 코드(`pip install bcrypt`)를 쓰거나, `htpasswd -nBC 12 ""`(입력을 묻는 방식, 출력 앞의 `:`는 지움)로 해시를 만든 뒤 JSON을 직접 구성합니다. 비밀번호를 명령줄 인자로 넘기지 않습니다.
- 바꾸고 싶으면 다시 넣어도 됩니다 — 다음 n8n 기동 때 적용됩니다.
- 들어갔는지 확인(값을 읽지 않음): `aws secretsmanager describe-secret --secret-id aws-lab/n8n/n8n/owner --query "length(VersionIdsToStages)"` → `1` 이상

**`anthropic-api-key`** — Anthropic 콘솔에서 발급한 Claude API 키입니다(#167 결정). n8n이 기동할 때 자격 증명으로 가져오고, 경보 요약 Lambda(#173)도 읽습니다. 비어 있으면 n8n은 뜨고 Claude 자격 증명만 건너뜁니다. 키는 화면 · 명령 기록에 남기지 않습니다:

```powershell
$s = Read-Host "Anthropic API 키" -AsSecureString          # 붙여 넣어도 화면에 보이지 않음
$f = New-TemporaryFile
[Net.NetworkCredential]::new('', $s).Password | Set-Content -NoNewline -Encoding ascii $f
aws secretsmanager put-secret-value --secret-id aws-lab/n8n/n8n/anthropic-api-key --secret-string "file://$f" --query VersionId --output text
Remove-Item $f; Remove-Variable s
```

- **요금은 AWS 크레딧이 아니라 Anthropic 계정으로 청구됩니다.** Anthropic 콘솔에서 월 사용 한도를 먼저 걸어 둡니다.
- 이 용도 전용 키를 새로 발급합니다(다른 곳에서 쓰는 키를 재사용하지 않음) — 새면 이 키만 폐기하면 됩니다.
- 바꾸고 싶으면(유출 · 교체) Anthropic 콘솔에서 옛 키를 폐기한 뒤 새 값을 다시 넣습니다 — n8n은 다음 기동, Lambda는 다음 호출부터 적용됩니다.
- 들어갔는지 확인(값을 읽지 않음): `aws secretsmanager describe-secret --secret-id aws-lab/n8n/n8n/anthropic-api-key --query "length(VersionIdsToStages)"` → `1` 이상

**`netbox-token`**(#254) — n8n 의 NetBox 데이터 품질 점검(워크플로 「NetBox 데이터 품질 점검」, 매시간)이 NetBox API 를 읽을 때 쓰는 토큰입니다. 40자 16진수 무작위 값을 한 번 넣습니다. NetBox DB 는 매일 새로 만들어지므로, UP 의 「NetBox 수집」 단계가 매번 읽기 전용 사용자 `n8n-reader`(IPAM 대역 · IP 보기만, 쓰기 불가)에 이 값으로 토큰을 다시 등록하고, n8n 은 기동할 때 같은 값으로 자격 증명 「NetBox (aws-lab)」을 만듭니다. 비어 있으면 둘 다 건너뛰고 점검 워크플로만 인증 오류로 실패합니다.

```powershell
$f = New-TemporaryFile
$b = New-Object byte[] 20
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
(-join ($b | ForEach-Object { $_.ToString('x2') })) | Set-Content -NoNewline -Encoding ascii $f   # 40자 16진수(NetBox v1 토큰 형식)
aws secretsmanager put-secret-value --secret-id aws-lab/n8n/n8n/netbox-token --secret-string "file://$f" --query VersionId --output text
Remove-Item $f
```

- 바꾸면: n8n 은 다음 기동, NetBox 는 다음 UP 부터 새 값. 클러스터가 켜져 있는 중에 바꿨다면 n8n 을 다시 시작하고 UP 을 한 번 더 실행합니다.
- 점검 결과는 n8n 실행 목록에서 봅니다. 문제(사용률 80% 이상 서브넷 · deprecated IP · 수집 데이터 없음)가 있으면 그 실행이 실패(빨간색)로 표시되고, 자세한 내용은 노드 「점검」의 출력에 있습니다. 결과가 바뀌면 Slack 으로도 알립니다(아래 「n8n → Slack 알림」).
- 들어갔는지 확인(값을 읽지 않음): `aws secretsmanager describe-secret --secret-id aws-lab/n8n/n8n/netbox-token --query "length(VersionIdsToStages)"` → `1` 이상

### n8n → Slack 알림 (#257)

n8n 워크플로는 SNS 주제 `aws-lab-alerts` 에 발행해 Slack ops 채널로 알립니다. 발행된 메시지는 기존 경보 요약 Lambda 가 받아 종류 「aws-lab n8n Notice」로 알아보고, 워크플로 이름 · 상태 · 요약 · 시각 네 필드만 Slack 으로 보냅니다. 그룹 메일에도 원문이 함께 갑니다.

n8n 에는 비밀 값을 넣지 않습니다. n8n 파드는 Pod Identity 로 역할 `aws-lab-dev-n8n` 을 받는데, 이 역할은 알림 역할 `aws-lab-dev-n8n-notify` 로 바꾸는 것만 할 수 있고, 알림 역할은 이 주제 하나에 발행만 할 수 있습니다. n8n 은 기동할 때 이 경로를 쓰는 자격 증명 「AWS (aws-lab notify)」를 만듭니다. STS 와 SNS 는 VPC 엔드포인트로 가므로 n8n 에 인터넷을 열지 않습니다. 이 자격 증명은 편집기에서 어떤 워크플로든 쓸 수 있으므로, n8n 편집기를 쓰는 사람은 이 주제에 발행할 수 있습니다.

NetBox 데이터 품질 점검은 결과가 바뀔 때만 알립니다. 정상에서 문제로 바뀌거나, 문제 내용이 바뀌거나, 문제에서 정상으로 돌아올 때입니다. 같은 결과가 이어지는 동안은 매시간 실행해도 다시 알리지 않습니다. UP 뒤 첫 실행은 이전 결과를 정상으로 보므로, 정상이면 조용하고 문제면 바로 알립니다. 수동 실행은 이전 결과를 저장하지 않습니다.

## 야간 점검 메일이 오면

매일 23:00(KST) EventBridge Scheduler가 점검 Lambda `aws-lab-nightly-check`를 부릅니다(`00-foundation/nightly-check.tf`, #250). Lambda는 서울 리전에 과금 자원(EKS · NAT · 실행 중 EC2 · RDS · 로드 밸런서 · 연결 안 된 EBS · 탄력적 IP)이 남았는지 세어, 남아 있으면 `aws-lab-alerts`로 종류 · 개수를 보냅니다. 원문 메일과 경보 요약(요약 메일 · Slack `cost`)으로 옵니다. 자동으로 지우지는 않습니다.

- 지우는 것을 잊었다면: 설계 8.3 순서(클러스터 자원 정리 → `25` → `30` → `20` → `10`)로 정리
- 일부러 켜 둔 것이면: 넘어감
- 점검 자체가 실패하면: CloudWatch 경보 `aws-lab-nightly-check-errors`가 옵니다. 로그 그룹 `/aws/lambda/aws-lab-nightly-check`(7일)에서 이유를 봅니다
- 손으로 돌려 보기: `aws lambda invoke --function-name aws-lab-nightly-check out.json` → `out.json`에 종류별 개수

## 감시 알림 메일이 오면 (#44)

`00-foundation/watch.tf`의 EventBridge 규칙이 위험한 관리 작업과 GuardDuty 결과(심각도 4 이상)를 `aws-lab-alerts`로 보냅니다. 막지는 않고 알리기만 합니다. 메일 본문은 이벤트 JSON이며, 제목 줄의 규칙 이름(`aws-lab-<이름>`)으로 종류를 압니다.

| 규칙 | 언제 |
|---|---|
| `root-activity` · `root-console-login` | 루트 사용자의 API 호출 · 콘솔 로그인 |
| `console-login-no-mfa` | MFA 없는 콘솔 로그인 |
| `iam-credential-create` | IAM 사용자 · 접근 키 · 로그인 프로필 생성 |
| `ci-role-change` · `oidc-provider-change` | `GitHubActions*` 역할 · OIDC 공급자 변경 |
| `admin-group-change` | `aws-lab-admins`에 사용자 넣기, 그룹 정책 변경 · 삭제 · 관리형 정책 붙이기 · 떼기, 그룹 삭제(빼기는 알리지 않음) |
| `cloudtrail-stop-delete` · `log-bucket-policy` | CloudTrail 중지 · 삭제 · 설정 변경, 로그 버킷 정책 · 수명 주기 · 버전 관리 변경 |
| `guardduty-disable` · `kms-key-disable` | GuardDuty 탐지기 변경 · 삭제, KMS 키 비활성화 · 삭제 예약 |
| `guardduty-finding` | GuardDuty 결과(Medium 이상) |
| `access-analyzer-finding` | Access Analyzer 외부 접근 결과(상태 ACTIVE) — 계정 밖에서 접근할 수 있는 자원이 생김(#87) |
| `access-analyzer-change` | 분석기 삭제, 보관 규칙 만들기 · 고치기 · 지우기 · 적용, 결과 상태 바꾸기 |
| `eks-access-change` | EKS 액세스 항목 · 액세스 정책, 클러스터 설정(공개 엔드포인트 허용 주소 · 로깅), Pod Identity 연결을 **CI 역할 · EKS 서비스 역할이 아닌 주체**가 바꿈(#111). 사람이 로컬에서 20-cluster를 apply하거나 Pod Identity를 시험해도 옵니다 |
| `ecr-scan-finding` | ECR 기본 스캔 결과에 **CRITICAL 또는 HIGH**가 1건 이상(#110). 메일의 `repository-name` · `image-digest`로 `aws ecr describe-image-scan-findings`를 보고, 쓰는 이미지면 차트 · 이미지 판 올리기를 검토합니다(#128) |
| `rds-event` | 이름이 `aws-lab-dev-`로 시작하는 RDS 인스턴스의 장애 조치 · 실패 · 저장 공간 부족 · 유지 보수 이벤트(#203, `aws-events.tf`). 생성 · 삭제 · 백업 이벤트는 매일 오므로 보내지 않습니다 |
| `health` · `health-global` | AWS Health — 서비스 장애 · 예정 작업 · 계정 공지(#203). 글로벌 · 계정 전체 이벤트는 us-east-1 규칙이 서울로 넘깁니다 |

- 본인이나 동료가 한 작업이면(예: 사람 apply로 `ci-deny.tf` 변경) 넘어갑니다. 아무도 하지 않은 작업이면 CloudTrail 이벤트 기록에서 주체 · 시각 · 원본 IP를 보고 이슈로 남깁니다.
- `guardduty-disable`은 기능을 켜는 호출에도, `kms-key-disable`은 계정의 모든 키에도 맞습니다.

### Access Analyzer 결과 메일이 오면 (#87)

`00-foundation/access-analyzer.tf`의 외부 접근 분석기(형식 `ACCOUNT`, 서울, 무료)가 낸 결과입니다. 메일의 `resource`(자원) · `principal`(누가) · `action`(무엇을) · `isPublic`을 봅니다.

- **의도한 접근**(예: 새로 만든 역할이 일부러 외부를 신뢰)이면 `access-analyzer.tf`에 보관 규칙을 더하는 PR을 올립니다. 이유를 주석으로 적습니다.
- **의도하지 않은 접근**이면 그 자원의 정책을 고치는 PR을 올립니다. 고친 뒤 결과는 자동으로 「해결(RESOLVED)」이 됩니다.
- GitHub Actions OIDC 역할 3개(plan · apply · nightly)는 보관 규칙 `github-actions-oidc-roles`로 미리 보관합니다. 보관 규칙은 **새 결과에만** 적용되므로, 처음 적용 때 이미 생긴 결과는 한 번 손으로 적용합니다.

```bash
aws accessanalyzer apply-archive-rule --region ap-northeast-2 \
  --analyzer-arn "$(aws accessanalyzer get-analyzer --region ap-northeast-2 --analyzer-name aws-lab-external-access --query analyzer.arn --output text)" \
  --rule-name github-actions-oidc-roles
# 남은 ACTIVE 결과 확인
aws accessanalyzer list-findings-v2 --region ap-northeast-2 \
  --analyzer-arn "$(aws accessanalyzer get-analyzer --region ap-northeast-2 --analyzer-name aws-lab-external-access --query analyzer.arn --output text)" \
  --filter '{"status":{"eq":["ACTIVE"]}}' --query 'findings[].[resourceType,resource]' --output table
```

## 클러스터 설정 점검 — Kubescape (#213)

켜진 클러스터를 외부 기준(NSA-CISA · MITRE ATT&CK · CIS EKS)으로 **한 번** 점검합니다. 클러스터 안쪽(RBAC · 파드 보안 · NetworkPolicy 빈틈)을 보며, AWS 계정 쪽은 Prowler(#213, 손두영)가 맡습니다. 상시 CI 연동은 하지 않습니다.

```powershell
# 처음 한 번 — Kubescape CLI 설치(https://kubescape.io/docs/install-cli/)
iwr -useb https://raw.githubusercontent.com/kubescape/kubescape/master/install.ps1 | iex

# 클러스터가 켜진 날(UP 뒤), PowerShell 7 에서
.\scripts\kubescape-scan.ps1                       # 기준 3개, 보고서는 D:\k8s-template\stage5\scan-<날짜>\kubescape
.\scripts\kubescape-scan.ps1 -Frameworks nsa       # 기준 하나만
```

- 읽기만 합니다. 결과를 Kubescape 클라우드로 보내지 않습니다(`--keep-local`). 이미지 취약점은 보지 않습니다(ECR 스캔이 맡음).
- kubectl 현재 컨텍스트가 `aws-lab-dev` 가 아니거나 클러스터가 꺼져 있으면 멈춥니다.
- `cis-eks-t1.7.0` 은 AWS 쪽 자료(EKS · ECR · IAM 정책별 연결)도 모아 **약 8분** 걸립니다(`aws login` 자격 증명 사용). 「Downloading cloud resources…」에서 멈춘 듯 보여도 기다립니다. `nsa` · `mitre` 는 1분 안.
- **보고서는 공개하지 않습니다** — 자원 이름 · 약점이 들어 있어 저장소 안 경로에는 쓰지 못하게 막았습니다. #213 에는 화면 끝의 요약 표(기준 · 점수 · 실패 통제 수)와 분류(의도함 / 고칠 것 / 해당 없음)만 올립니다.

## ECR 캐시 저장소 정리 (#27)

외부 이미지는 ECR pull-through cache로 받습니다. 캐시가 이미지를 처음 받을 때 만드는 저장소(`quay/…` · `ecr-public/…` · `k8s/…` · `ghcr/…`)는 **Terraform 상태 밖**이라 `00-foundation`을 지워도 남습니다. 저장 요금(GB당 월 0.10달러)이 들므로, 정리할 때는 사람이 지웁니다.

```powershell
# 캐시가 만든 저장소 목록
aws ecr describe-repositories --query "repositories[?starts_with(repositoryName, 'quay/') || starts_with(repositoryName, 'ecr-public/') || starts_with(repositoryName, 'k8s/') || starts_with(repositoryName, 'ghcr/')].repositoryName" --output text
# 하나 지우기(이미지까지)
aws ecr delete-repository --repository-name <이름> --force
```

평소에는 지울 필요가 없습니다. 수명 주기(최근 5개 유지)가 저장소마다 오래된 이미지를 지웁니다.
