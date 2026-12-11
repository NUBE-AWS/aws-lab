# aws-lab — AWS EKS 프로젝트

팀의 온프레미스 쿠버네티스 설계를 **AWS 관리형 서비스 위주로 재설계**하고, EKS 위에 업무 앱 세 개(NetBox · GLPI · n8n)를 올린 프로젝트입니다. AWS 인프라는 **Terraform 스택 다섯 개**로 나눠 코드로 관리하고, 클러스터 안의 앱과 정책은 **Argo CD GitOps**로 관리합니다. 모든 변경은 PR로 하고, 다른 사람이 승인해 병합하면 CI가 **GitHub OIDC**로 역할을 받아 자동으로 적용합니다.

> **English summary** — A two-person project that redesigns an on-premises Kubernetes platform for AWS. Terraform (five stacks with remote-state contracts) builds VPC, EKS with Karpenter, RDS and the account baseline. Argo CD deploys three business apps and the platform add-ons from this repository. Every change goes through a reviewed PR; CI applies it with keyless GitHub OIDC roles.

운영 절차(비밀 값 넣기, 사람이 적용하는 변경, 경보 메일 처리 등)는 [운영 안내](docs/operations.md)에 있습니다.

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

## 경보가 사람에게 닿는 경로

![경보 경로](docs/images/alerting.png)

GuardDuty 탐지와 CloudTrail의 관리자 권한 사용은 EventBridge 규칙을 거쳐, CloudWatch 경보와 예산 알림은 바로 SNS 주제 `aws-lab-alerts`로 모입니다. 원문은 팀 그룹 메일로 가고, 요약 Lambda가 계정 ID · IP 같은 민감 값을 가린 한국어 요약을 메일과 Slack으로 보냅니다.

## 핵심 설계 결정

**스택을 다섯 개로 나눴습니다.** `00-foundation`(계정 기반 · 신원 · 보안), `10-network`, `20-cluster`, `30-data`, `25-addons`(Argo CD)가 각자 상태 파일을 갖고, 스택 사이의 값은 `terraform_remote_state` 출력으로만 주고받습니다. 한 스택의 실수가 다른 스택에 번지지 않고, 계정 기반처럼 오래 두는 자원과 네트워크 · 클러스터 · 데이터를 따로 적용할 수 있습니다.

**입구에서 위치와 사람을 모두 확인합니다.** ALB가 출처 IP(보안 그룹)와 사람(Cognito MFA)을 함께 확인하고, Kyverno가 모든 HTTPRoute에 로그인 필터를 요구합니다. 로그인 없는 경로는 GLPI Agent용 정확 일치 경로 두 개뿐이고, 그 경로도 출처 IP와 Basic 인증으로 좁혔습니다.

**키 없는 CI와 최소 권한을 씁니다.** GitHub Actions는 OIDC로 plan(읽기 전용) · apply 역할을 받고, apply 역할에는 CI 자신의 권한 · CloudTrail · GuardDuty를 바꿀 수 없게 명시적 거부를 붙였습니다. 사람은 MFA가 있는 IAM 사용자로 `aws login`을 써서 임시 자격 증명만 받습니다.

## 확인한 결과

**비용.** 사용액은 2026-12-09까지 약 41.5달러이고 모두 크레딧으로 상쇄되었습니다. 월 100달러 예산과 85% · 100% · 예측 100% 알림으로 감시합니다.

**자동 확장.** 2026-12-08 부하 시험(#240)에서 CPU 1개를 요청하는 파드 세 개를 띄우자 Karpenter가 노드를 한 대 더해 67초 뒤 모두 실행되었고, 파드를 지우자 빈 노드를 120초 뒤 회수했습니다. 이어서 k6로 요청 28만 8천여 건을 보냈고 실패는 0건이었으며, HPA가 echo 파드를 1개에서 4개로 늘렸다가 부하가 끝난 뒤 1개로 줄였습니다. 아래 그래프는 그때의 CloudWatch Container Insights 기록입니다.

![부하 시험 — 노드 수와 시험 파드 수](docs/images/load-test-scaling.png)

**구축 뒤 검증.** 만든 통제가 실제로 막고 기록하는지 보려고, 구축을 마친 뒤 미리 정해 둔 검증 목록 23개 항목을 하나씩 시험했고 모두 설계대로 동작했습니다(#102). 아래는 영역마다 무엇을 막으려 했고 어떻게 시험했는지입니다.

계정과 기록에서는 도난당한 비밀번호나 키만으로 들어오지 못하고, 누가 무엇을 했는지가 고쳐지지 않게 하려 했습니다. 사람은 MFA로만 로그인하고 오래 쓰는 접근 키는 하나도 없으며, 로그아웃한 세션과 MFA 단계에서 멈춘 로그인은 거부되었습니다. CloudTrail 로그 파일 검증으로 감사 기록이 바뀌지 않았음을 확인했고, 관리자 권한 사용을 알리는 감시 규칙은 실제로 경보를 내 메일이 도착했습니다. 다만 로그 버킷 정책, 관리자 그룹, 외부 접근 분석 결과를 알리는 세 규칙은 실제로 울리려면 운영 설정을 바꿔야 해서, 같은 모양의 이벤트를 규칙에 넣어 보는 시험으로 대신했습니다.

CI와 병합에서는 CI가 탈취되거나 한 사람이 혼자 바꾸더라도 운영 환경을 마음대로 고치지 못하게 하려 했습니다. CI가 쓰는 AWS 역할은 자기 권한, CloudTrail, GuardDuty를 바꾸려 하면 명시적 거부로 실패했고, 실제 적용 결과는 PR에서 본 plan과 같았습니다. main 브랜치에는 직접 push, 검사 실패, 승인 없음, 자기 PR 자기 승인 중 어느 방법으로도 병합되지 않았습니다.

AWS 권한에서는 파드 하나가 뚫려도 다른 앱이나 계정 전체의 권한으로 번지지 않게 하려 했습니다. 노드의 AWS 자격 증명은 파드에서 꺼낼 수 없었고, 앱마다 따로 준 역할(EKS Pod Identity)은 정해진 클러스터와 서비스 계정에서만 받을 수 있었습니다. DB 계정을 만드는 작업(Job)이 허용 밖의 AWS 요청을 하면 AccessDenied로 거부되고 CloudTrail에 남았습니다.

배포와 정책에서는 검토되지 않은 정의가 클러스터에 들어오지 못하게 하려 했습니다. GitOps 도구인 Argo CD는 정책 같은 앞 단계가 정상이 되기 전에는 업무 앱을 배포하지 않았고, 기본 관리자 계정 로그인은 401로 막혔습니다. 업무 앱용 프로젝트가 허용하지 않은 네임스페이스로 배포하거나 초기 설치용 프로젝트로 네임스페이스와 네트워크 정책을 만들려는 시도는 모두 거부되었고, Argo CD를 재기동해도 이 제한이 그대로였습니다. 정책 엔진 Kyverno는 Deployment 같은 관리 주체 없이 단독으로 만든 파드를 거부했고, 구축 뒤 정책 보고서 154건에 위반이 하나도 없었습니다.

네트워크에서는 허락하지 않은 통신이 기본으로 막히게 하려 했습니다. 정책이 연결을 막을 때마다 남는 판정 로그를 켠 채로, 네임스페이스마다의 기본 거부와 클러스터 전체에 거는 상위 네트워크 정책이 실제로 거부하는 것을 확인했습니다. 인터넷 쪽 로드 밸런서(ALB)에서 오는 요청도, 앱으로 들어오는 허용 정책을 지우자 파드에 닿지 못했다가 정책이 돌아오자 다시 정상이 되었습니다.

비밀과 로그인에서는 앱이 남의 비밀을 읽지 못하고 로그인 없이 화면에 들어오지 못하게 하려 했습니다. GLPI가 NetBox의 DB 비밀번호를 가져오도록 설정하자 Kyverno가 배포 단계에서 거부했고, 로그인하지 않은 요청은 모두 Cognito 로그인 화면으로 보내졌습니다. DB 계정 작업을 여러 번 되풀이해도 저장된 비밀번호는 바뀌지 않았고 로그에 비밀번호가 남지 않았습니다. 허용한 외부 레지스트리가 아닌 곳의 이미지는 받아지지 않았습니다.

복구와 운영에서는 장애가 났을 때 되살리는 데 걸리는 시간을 재려 했습니다. RDS는 수동 스냅샷에서 새 인스턴스로 복원하는 데 약 13분이 걸렸고 데이터가 일치했습니다. 장애 주입 도구 AWS FIS로 스팟 노드 회수 예고를 보내자 앱이 약 2분 만에 다른 노드에서 다시 떴고, 빈 상태에서 환경 전체를 세우는 데 약 34분이 걸렸습니다.

**차단 시험.** 공격자가 업무 앱 파드 하나를 장악했다고 가정하고, 그 파드에서 더 나아갈 수 있는 공격 8가지를 시도해 모두 막히는 것을 확인했습니다(#102). 시험은 업무 네임스페이스와 같은 보안 설정을 가진 별도 시험 공간에서 했고, 위험한 파드는 API 서버가 검사만 하고 실제로 만들지 않는 방식(서버 쪽 dry-run)으로 요청했습니다.

먼저 자격 증명을 훔치는 시도입니다. 노드 메타데이터 서비스에서 노드의 AWS 자격 증명을 꺼내려 하자, 파드에서는 메타데이터 서비스에 닿지 않게 한 설정(IMDSv2 홉 한도 1)과 상위 네트워크 정책 때문에 토큰 요청부터 실패했습니다. 파드에 붙은 쿠버네티스 토큰으로 Secret과 권한을 조회하려 하자 API 서버로 가는 연결부터 막혔고, 권한(RBAC)으로도 같은 요청이 거부되었습니다.

다음은 옆으로 옮겨 가거나 권한을 높이는 시도입니다. 다른 네임스페이스의 NetBox와 Redis에 접속하려 하자 네트워크 정책이 막았고, 닿는 곳은 이름 조회(CoreDNS)뿐이었습니다. 노드 전체를 장악할 수 있는 특권 파드, 노드 디스크를 붙이는 파드, 노드 네트워크나 프로세스를 함께 쓰는 파드는 쿠버네티스 기본 파드 보안 기준(PSA baseline)이 모두 거부했고, 허용하지 않은 레지스트리의 이미지는 Kyverno가 거부했습니다. 보안 등급 라벨 바꾸기, 파드 보안 기준 낮추기, 다른 네임스페이스의 비밀을 읽는 설정, 로그인 없는 경로 만들기처럼 통제 자체를 끄려는 시도도 Kyverno가 모두 거부했습니다. 새 파드가 뜨자마자 금지된 곳에 접속해 보는 시험에서도, 이번 측정에서는 기동 직후부터 연결되지 않았습니다.

마지막으로 바깥에서 클러스터 관리 API에 닿는 시도입니다. 허용 목록에 없는 네트워크(AWS CloudShell)에서는 관리자 자격 증명이 있어도 EKS API에 연결 자체가 되지 않았습니다. 이와 별도로 실제 네트워크 정책에서 계산한 허용 흐름이 설계 문서의 허용 목록과 같았고, 앱 3개에서 목적지 11곳으로 가는 33가지 연결을 직접 시도한 결과도 모두 설계와 같았습니다.

**외부 기준 점검.** 우리가 정한 시험 외에 Kubescape(클러스터), AWS Service Screener(서비스별 설정), Prowler(계정)로 공개 기준에 비춰 점검했고(#213), 나온 결과 중 고칠 것은 PR 4개로 반영했습니다. 기본 서비스 계정의 토큰 자동 부여를 끄고(#216), ALB가 TLS 1.2 미만을 받지 않게 했으며(#217), Cognito 비밀번호를 12자 이상으로 하고 SSM 문서의 공개 공유를 막았고(#218), S3 VPC 엔드포인트 정책을 좁혔습니다(#226).

**탐지.** GuardDuty 런타임 모니터링으로 시험용 C&C 도메인 질의를 실제로 탐지하고 Slack 알림까지 받는 것을 확인했습니다.

**협업.** 두 사람이 PR 130여 개와 이슈 100여 개로 작업했고, main 브랜치는 다른 사람의 승인과 검사 통과가 있어야 병합됩니다. 결정과 시험 기록은 모두 이 저장소의 이슈에 있습니다.

## 역할 분담

`kimeopeum77-ai`가 네트워크(`10-network`) · 클러스터(`20-cluster`) · 데이터(`30-data`)를 맡았고, `son-dy`가 계정 기반과 신원(`00-foundation`의 IAM · Cognito · GitHub OIDC), 클러스터 액세스 항목과 Pod Identity, Argo CD · External Secrets, CI 워크플로(`.github/`)를 맡았습니다. 리뷰는 서로의 PR을 승인하는 방식으로 했습니다.

## 디렉터리

`bootstrap/`은 Terraform 상태 버킷, `envs/dev/`는 스택 다섯 개, `gitops/`는 Argo CD가 배포하는 루트 Application · 플랫폼 · 정책 · 업무 앱, `.github/`는 plan · apply · 보안 검사 워크플로, `scripts/`는 점검 스크립트, `docs/`는 운영 안내와 그림입니다.
