# aws-lab — AWS EKS 프로젝트

팀의 온프레미스 쿠버네티스 설계를 **AWS 관리형 서비스 위주로 재설계**하고, EKS 위에 업무 앱 세 개(NetBox · GLPI · n8n)를 올린 프로젝트입니다. AWS 인프라는 **Terraform 스택 다섯 개**로 나눠 코드로 관리하고, 클러스터 안의 앱과 정책은 **Argo CD GitOps**로 관리합니다. 모든 변경은 PR로 하고, 다른 사람이 승인해 병합하면 CI가 **GitHub OIDC**로 역할을 받아 자동으로 적용합니다. 비용을 줄이기 위해 아침에 실행 한 번으로 세우고 작업이 끝나면 모두 지웁니다.

> **English summary** — A two-person project that redesigns an on-premises Kubernetes platform for AWS. Terraform (five stacks with remote-state contracts) builds VPC, EKS with Karpenter, RDS and the account baseline. Argo CD deploys three business apps and the platform add-ons from this repository. Every change goes through a reviewed PR; CI applies it with keyless GitHub OIDC roles. The cluster is created every working morning and destroyed after work, which kept the usage at about 42 USD through 2026-12-09, all covered by credits.

운영 절차(켜기 · 끄기, 비밀 값 넣기, 경보 메일 처리 등)는 [운영 안내](docs/operations.md)에 있습니다.

## 구성

![aws-lab 구성도](docs/images/architecture.png)

관리자의 요청은 번호 순서대로 지나갑니다. Route 53이 이름을 답하고(①), ALB가 보안 그룹으로 허용 주소인지 확인한 뒤 ACM 인증서로 HTTPS 연결을 맺습니다(②). ALB는 Cognito MFA 로그인을 거친 요청만 통과시키고(③), Gateway API 규칙에 따라 앱 파드로 보냅니다(④). 앱은 TLS로 RDS에 접속합니다(⑤).

ALB에서 앱 파드까지의 구간과 n8n이 클러스터 안에서 NetBox · GLPI를 부르는 구간도 TLS 1.3으로 암호화합니다(#245). 앱 파드는 뜰 때마다 자체 서명 인증서를 만들어 메모리에만 두고, ALB와 n8n은 그 인증서를 검증하지 않으므로 이 구간 TLS는 도청을 막는 암호화이고 파드를 인증하지는 않습니다. 클러스터 안은 네임스페이스마다 기본 거부 NetworkPolicy 위에 필요한 흐름만 열었습니다. 파드의 AWS 권한은 EKS Pod Identity로 앱마다 따로 주고, 비밀 값은 External Secrets가 Secrets Manager에서 가져옵니다.

EKS 컨트롤 플레인은 허용 주소에서만 닿습니다. Argo CD는 NAT를 거쳐 GitHub에서 정의를 받아 오고, GitHub Actions는 OIDC로 받은 역할로 Terraform을 적용합니다. 그림은 [docs/diagrams/architecture.py](docs/diagrams/architecture.py)로 다시 그릴 수 있습니다.

## 변경이 적용되는 흐름

```mermaid
flowchart LR
  PR[PR 열기] --> CHK[자동 검사<br/>fmt · plan · Trivy<br/>kubeconform · Kyverno 테스트]
  CHK --> REV[다른 사람의 승인]
  REV --> MERGE[main 병합]
  MERGE -->|Terraform 변경| APPLY[GitHub Actions<br/>OIDC apply 역할<br/>바뀐 스택만 적용]
  MERGE -->|gitops 변경| ARGO[Argo CD<br/>자동 동기화]
  APPLY --> AWS[(AWS 자원)]
  ARGO --> K8S[(클러스터 안 앱 · 정책)]
```

자원의 정의는 AWS 콘솔이나 `kubectl`로 직접 바꾸지 않고 PR로 올립니다. 비밀 값 넣기처럼 코드에 둘 수 없는 일과, CI 역할에 거부를 걸어 둔 변경(CI 권한 · CloudTrail · GuardDuty)의 적용만 운영 안내의 절차대로 사람이 합니다. PR에서는 Terraform plan 결과와 보안 검사 결과가 자동으로 붙고, 작성자가 아닌 사람이 승인해야 병합됩니다. 병합하면 Terraform 변경은 GitHub Actions가 바뀐 스택만 적용하고, 클러스터 안의 변경은 Argo CD가 main을 보고 맞춥니다. 그래서 저장소의 main이 곧 지금 돌고 있는 환경의 정의입니다.

## 매일 켜고 끄는 순서

```mermaid
flowchart LR
  subgraph UP[아침 UP]
    direction LR
    U0[00-foundation<br/>상시] --> U1[10-network] --> U2[20-cluster · 30-data<br/>동시] --> U3[EKS API 임시 허용] --> U4[25-addons<br/>Argo CD] --> U5[입구 점검 · NetBox 수집] --> U6[임시 허용 되돌리기]
  end
  subgraph DOWN[작업 뒤 DOWN]
    direction LR
    D1[EKS API 임시 허용] --> D2[하위 Application<br/>단계별 삭제] --> D3[25-addons 삭제] --> D4[30-data · 20-cluster<br/>동시 삭제] --> D5[10-network 삭제]
  end
```

켜 두면 요금이 나가는 자원(EKS, NAT, ALB, RDS)은 작업하는 동안에만 있습니다. 켤 때는 의존 순서대로 세우고, 끌 때는 클러스터가 만든 자원(ALB, EBS, Karpenter 노드)을 클러스터 안 컨트롤러가 먼저 지우게 한 뒤 역순으로 지웁니다. CI는 EKS API가 필요한 동안에만 자기 주소를 허용 목록에 넣고, 작업이 끝나면 되돌립니다.

## 경보가 사람에게 닿는 경로

![경보 경로](docs/images/alerting.png)

GuardDuty 탐지와 CloudTrail의 관리자 권한 사용은 EventBridge 규칙을 거쳐, CloudWatch 경보와 예산 알림은 바로 SNS 주제 `aws-lab-alerts`로 모입니다. 원문은 팀 그룹 메일로 가고, 요약 Lambda가 계정 ID · IP 같은 민감 값을 가린 한국어 요약을 메일과 Slack으로 보냅니다.

## 핵심 설계 결정

**스택을 다섯 개로 나눴습니다.** `00-foundation`(계정 기반 · 신원 · 보안), `10-network`, `20-cluster`, `30-data`, `25-addons`(Argo CD)가 각자 상태 파일을 갖고, 스택 사이의 값은 `terraform_remote_state` 출력으로만 주고받습니다. 한 스택의 실수가 다른 스택에 번지지 않고, 상시 자원과 매일 지우는 자원을 나눠 관리할 수 있습니다.

**입구에서 위치와 사람을 모두 확인합니다.** ALB가 출처 IP(보안 그룹)와 사람(Cognito MFA)을 함께 확인하고, Kyverno가 모든 HTTPRoute에 로그인 필터를 요구합니다. 로그인 없는 경로는 GLPI Agent용 정확 일치 경로 두 개뿐이고, 그 경로도 출처 IP와 Basic 인증으로 좁혔습니다.

**키 없는 CI와 최소 권한을 씁니다.** GitHub Actions는 OIDC로 plan(읽기 전용) · apply 역할을 받고, apply 역할에는 CI 자신의 권한 · CloudTrail · GuardDuty를 바꿀 수 없게 명시적 거부를 붙였습니다. 사람은 MFA가 있는 IAM 사용자로 `aws login`을 써서 임시 자격 증명만 받습니다.

**매일 세우고 매일 지웁니다.** 아침에 `UP` 실행이 00 → 10 → 20 · 30 → 25 순서로 세우고, 작업이 끝나면 `DOWN` 실행이 25 → 30 · 20 → 10 순서로 지웁니다. 매일 밤 과금 자원이 남았는지 점검해 남아 있으면 이슈로 알립니다.

**업무 데이터는 하루를 넘기지 않습니다(#263).** 비용을 우선해 두 RDS를 `DOWN`에서 최종 스냅샷 없이 지우므로, 매일 `UP`은 빈 DB에서 시작합니다. NetBox의 VPC 대역 · IP는 `UP`의 수집 단계가 다시 채우지만, 사람이 넣은 데이터, GLPI 자산 기록, n8n 실행 기록은 다음 날 남지 않습니다. 남겨야 하는 날에는 지우기 전에 수동 스냅샷을 만들고, 다음 `UP`에서 `30-data` 변수 `snapshot_identifier`로 복원합니다. 데이터 보존은 운영 단계의 과제입니다. 매일 스냅샷을 만들고 자동으로 복원하면 데이터가 이어지는 이점이 있지만, 매일 도는 `UP` · `DOWN`에 실패 지점과 시간이 늘어나는 위험이 있어 쓰지 않습니다.

## 확인한 결과

**비용.** 사용액은 2026-12-09까지 약 41.5달러이고 모두 크레딧으로 상쇄되었습니다. 월 100달러 예산과 85% · 100% · 예측 100% 알림으로 감시합니다.

**자동 확장.** 2026-12-08 부하 시험(#240)에서 CPU 1개를 요청하는 파드 세 개를 띄우자 Karpenter가 노드를 한 대 더해 67초 뒤 모두 실행되었고, 파드를 지우자 빈 노드를 120초 뒤 회수했습니다. 이어서 k6로 요청 28만 8천여 건을 보냈고 실패는 0건이었으며, HPA가 echo 파드를 1개에서 4개로 늘렸다가 부하가 끝난 뒤 1개로 줄였습니다. 아래 그래프는 그때의 CloudWatch Container Insights 기록입니다.

![부하 시험 — 노드 수와 시험 파드 수](docs/images/load-test-scaling.png)

**차단 시험.** netpol-analyzer로 설계의 허용 흐름과 실제 NetworkPolicy가 일치하는지 확인했고, 파드 하나를 장악했다고 가정한 공격 시나리오와 허용 목록 밖에서의 EKS API 접근을 포함한 8가지가 모두 차단되었습니다(#102). Kubescape로 클러스터 설정을 점검합니다.

**탐지.** GuardDuty 런타임 모니터링으로 시험용 C&C 도메인 질의를 실제로 탐지하고 Slack 알림까지 받는 것을 확인했습니다.

**협업.** 두 사람이 PR 130여 개와 이슈 100여 개로 작업했고, main 브랜치는 다른 사람의 승인과 검사 통과가 있어야 병합됩니다. 결정과 시험 기록은 모두 이 저장소의 이슈에 있습니다.

## 역할 분담

`kimeopeum77-ai`가 네트워크(`10-network`) · 클러스터(`20-cluster`) · 데이터(`30-data`)를 맡았고, `son-dy`가 계정 기반과 신원(`00-foundation`의 IAM · Cognito · GitHub OIDC), 클러스터 액세스 항목과 Pod Identity, Argo CD · External Secrets, CI 워크플로(`.github/`)를 맡았습니다. 리뷰는 서로의 PR을 승인하는 방식으로 했습니다.

## 디렉터리

`bootstrap/`은 Terraform 상태 버킷, `envs/dev/`는 스택 다섯 개, `gitops/`는 Argo CD가 배포하는 루트 Application · 플랫폼 · 정책 · 업무 앱, `.github/`는 plan · apply · 켜기 · 끄기 · 보안 검사 워크플로, `scripts/`는 점검 스크립트, `docs/`는 운영 안내와 그림입니다.
