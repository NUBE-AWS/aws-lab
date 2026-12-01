# 25-addons — 클러스터 안의 시작점: Argo CD · 프로젝트 3개 · 루트 Application (설계 7.2 · 7.3, 가이드 13장, #91)
#
# - 지금은 사람이 로컬에서 적용한다(CI plan · UP 은 이 스택을 건너뜀, 설계 7.4). #93 이후(개발 환경 한정) UP · DOWN 이
#   실행 중에만 러너 IP · 임시 액세스 항목을 열고 이 스택까지 적용 · 삭제한다. PR plan 은 그 뒤에도 이 스택을 건너뛴다(plan 역할은 읽기 전용).
# - 적용은 00 → 10 → 20 → 30 다음 마지막, 삭제는 맨 처음(emergency-down 은 여기에 자원이 남아 있으면 멈춘다, #77).
# - 릴리스를 둘로 나눈다: Application · AppProject 종류(CRD)는 첫 릴리스가 설치하므로, 같은 적용에서
#   kubernetes_manifest 로 다룰 수 없다 → 프로젝트 · 루트도 Helm 릴리스(argocd-apps 차트)로 만든다(가이드 13.2).
# - Helm 값 키는 validate 가 검사하지 않는다 → 차트 argo-cd 10.20.0 · argocd-apps 2.0.10 의 values.yaml 과 대조함(2026-11-30).

data "aws_caller_identity" "current" {}

locals {
  ecr_registry = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com"

  # 이미지는 ECR pull-through 캐시 주소로(설계 5.3 · 6.4). 차트 기본값: quay.io/argoproj/argocd,
  # ecr-public.aws.com/docker/library/redis(캐시 원본 public.ecr.aws 와 같은 저장소인지는 첫 pull 뒤 digest 로 확인).
  argocd_image = "${local.ecr_registry}/${var.quay_cache_prefix}/argoproj/argocd"
  redis_image  = "${local.ecr_registry}/${var.ecr_public_cache_prefix}/docker/library/redis"

  # digest 고정(#128 A1 PR 3). argo-cd 차트는 「repository:tag」로 잇고(digest 키 없음) → tag 에 「<판>@sha256:<인덱스 digest>」.
  # - argocd_image_tag: global.image.tag — 서버 · repo-server · 컨트롤러 · applicationset · notifications · commit-server ·
  #   redis 초기화 Job 이 모두 이 값을 따른다(차트 argo-cd.defaultTag). 판은 차트 10.20.0 의 앱 판 v3.6.3 과 같아야 한다.
  # - redis_image_tag: 차트 기본 태그 8.6.4-alpine 그대로 + digest. NetBox Redis(gitops/apps/netbox)와 같은 digest.
  # - 업스트림(quay.io · public.ecr.aws) · ECR 캐시의 다중 아키텍처 인덱스 digest 일치 확인(2026-12-01).
  # - 차트 판을 올릴 때: var.argocd_chart_version 과 함께 두 태그 · digest 를 바꾼다 — 남기면 옛 이미지로 뜬다.
  argocd_image_tag = "v3.6.3@sha256:f2e45010dbd6aeff01b845d212b436b2d8e7f44d90d437274906c2ab21e59e0d"
  redis_image_tag  = "8.6.4-alpine@sha256:2cc044fc5a07c9b701f8f1255a309ae9ad7856e694ac03513bf3648c01e40763"

  # Application 객체의 건강 판정(Argo CD 문서 Resource Health 「Argocd App」). 기본 설정은 판정하지 않아
  # 루트의 sync-wave 가 하위 Application 이 Healthy 가 되기를 기다리지 않는다(가이드 13.7 3단계).
  application_health_lua = join("\n", [
    "hs = {}",
    "hs.status = \"Progressing\"",
    "hs.message = \"\"",
    "if obj.status ~= nil then",
    "  if obj.status.health ~= nil then",
    "    hs.status = obj.status.health.status",
    "    if obj.status.health.message ~= nil then",
    "      hs.message = obj.status.health.message",
    "    end",
    "  end",
    "end",
    "return hs",
    "",
  ])
}

# 릴리스 1 — Argo CD 본체와 CRD. 파드가 준비될 때까지 기다린다(첫 설치는 캐시가 원본에서 받으므로 더 걸릴 수 있음).
resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true

  wait    = true
  timeout = 600

  # 캐시 접두어가 00-foundation 의 pull-through 규칙과 다르면 이미지를 받지 못해 timeout 으로 실패한다 → plan 에서 멈춘다.
  lifecycle {
    precondition {
      condition = alltrue([
        contains(local.foundation.cache_prefixes, var.quay_cache_prefix),
        contains(local.foundation.cache_prefixes, var.ecr_public_cache_prefix),
      ])
      error_message = "quay_cache_prefix / ecr_public_cache_prefix must be in the 00-foundation output cache_prefixes."
    }
  }

  values = [yamlencode({
    global = {
      # 이 시점의 노드는 CriticalAddonsOnly 테인트가 있는 시스템 노드뿐(설계 3.3). 구성 요소별 값이 비면 global 을 따른다.
      tolerations = [{
        key      = "CriticalAddonsOnly"
        operator = "Exists"
      }]

      # 구성 요소별 이미지 값이 비면 global 을 따른다(Redis secret-init Job 포함). 기본으로 꺼진 것(Redis HA ·
      # exporter · 확장 설치기)의 이미지는 바꾸지 않는다 — 켜면 그 주소도 함께 바꾼다.
      image = {
        repository = local.argocd_image
        tag        = local.argocd_image_tag
      }
    }

    configs = {
      cm = {
        # 내장 admin 끔 — 켜면 초기 비밀번호가 argocd-initial-admin-secret 으로 남는다. 화면 로그인은 Cognito 로만(설계 4.3),
        # 그 전에는 화면 없이 kubectl 과 Git 으로 다룬다.
        "admin.enabled" = false

        "resource.customizations.health.argoproj.io_Application" = local.application_health_lua
      }
    }

    # Cognito 를 OIDC 제공자로 직접 쓴다 → Dex 불필요(받을 외부 이미지도 하나 줄어듦).
    dex = {
      enabled = false
    }

    redis = {
      image = {
        repository = local.redis_image
        tag        = local.redis_image_tag
      }
    }
  })]
}

# 릴리스 2 — 프로젝트 3개와 루트 Application(설계 7.3). default 프로젝트는 여기서 비우지 않는다 —
# Argo CD 가 이미 만든 객체와 충돌할 수 있어, gitops 의 맨 앞 wave 에서 덮어쓴다(PR 2, 가이드 14장).
resource "helm_release" "argocd_apps" {
  depends_on = [helm_release.argocd]

  name       = "argocd-apps"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = helm_release.argocd.namespace

  values = [yamlencode({
    projects = {
      # 루트 Application 전용. argocd 네임스페이스에 닿는 프로젝트는 사실상 관리자 권한 → 이 프로젝트 하나로 줄인다.
      bootstrap = {
        namespace   = helm_release.argocd.namespace
        description = "Root application only (design 7.3)"
        sourceRepos = [var.git_repo_url]
        destinations = [{
          server    = "https://kubernetes.default.svc"
          namespace = helm_release.argocd.namespace
        }]
        clusterResourceWhitelist = []
        namespaceResourceWhitelist = [
          { group = "argoproj.io", kind = "Application" },
          { group = "argoproj.io", kind = "AppProject" },
          { group = "external-secrets.io", kind = "ExternalSecret" },
          { group = "gateway.networking.k8s.io", kind = "HTTPRoute" },
        ]
      }

      # 컨트롤러 · 정책 · 플랫폼 Job. 목적지는 이름 목록(argocd 제외, 변수 검증), 클러스터 범위 자원(CRD · ClusterRole 등) 허용.
      platform = {
        namespace   = helm_release.argocd.namespace
        description = "Platform components (design 7.3)"
        sourceRepos = var.platform_source_repos
        destinations = [for ns in concat(var.platform_namespaces, var.app_namespaces) : {
          server    = "https://kubernetes.default.svc"
          namespace = ns
        }]
        clusterResourceWhitelist = [{
          group = "*"
          kind  = "*"
        }]
      }

      # 업무 앱. 출처는 이 저장소 하나, 목적지는 업무 네임스페이스뿐, 클러스터 범위 자원 없음.
      # 로그인 설정(ListenerRuleConfiguration)은 플랫폼만 — 업무 앱이 인증 없는 설정으로 우회하지 못하게(설계 4.3).
      apps = {
        namespace   = helm_release.argocd.namespace
        description = "Workload apps (design 7.3)"
        sourceRepos = [var.git_repo_url]
        destinations = [for ns in var.app_namespaces : {
          server    = "https://kubernetes.default.svc"
          namespace = ns
        }]
        clusterResourceWhitelist = []
        namespaceResourceBlacklist = [{
          group = "gateway.k8s.aws"
          kind  = "ListenerRuleConfiguration"
        }]
      }
    }

    applications = {
      # main 의 gitops/root 만 본다(병합된 상태만 배포). 자동 동기화 · selfHeal 켬, prune 끔 —
      # 루트가 하위 Application 을 스스로 지우지 않게. 삭제는 설계 8.3 순서로 사람이 한다.
      # gitops/root 가 저장소에 생기기 전(PR 2)에는 동기화 오류가 정상이다.
      root = {
        namespace = helm_release.argocd.namespace
        project   = "bootstrap"
        source = {
          repoURL        = var.git_repo_url
          targetRevision = var.git_revision
          path           = var.root_path
          helm = {
            # Terraform → GitOps 로 넘기는 값 14개(설계 7.2, #148 로 MariaDB 2개 추가). 비밀 값은 없다. 키 이름은 루트 차트가 읽는 이름.
            # 워크로드 역할 ARN 은 넘기지 않는다 — Pod Identity 연결이 AWS 쪽(20-cluster pod-identity.tf)에 있다.
            values = yamlencode({
              clusterName            = local.cluster_name
              vpcId                  = local.vpc_id
              karpenterQueueName     = local.karpenter_queue_name
              karpenterNodeRoleName  = local.karpenter_node_role_name
              certificateArn         = local.certificate_arn
              dbMasterSecretArn      = local.master_user_secret_arn
              dbAddress              = local.db_address
              mariadbMasterSecretArn = local.mariadb_master_user_secret_arn
              mariadbAddress         = local.mariadb_address
              allowedCidrs           = var.allowed_cidrs
              ecrRegistry            = local.ecr_registry
              cognitoUserPoolArn     = local.cognito_user_pool_arn
              cognitoClientId        = local.cognito_client_id
              cognitoDomain          = local.cognito_domain
            })
          }
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = helm_release.argocd.namespace
        }
        syncPolicy = {
          automated = {
            selfHeal = true
            prune    = false
          }
        }
      }
    }
  })]
}
