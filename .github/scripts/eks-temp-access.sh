#!/usr/bin/env bash
# CI 가 25-addons 를 적용 · 삭제하는 동안에만 EKS API 를 연다(#93, 개발 환경 한정 결정).
#
#   eks-temp-access.sh open   — 엔드포인트 허용 목록에 러너 IP /32 를 더하고, 적용 역할의 임시 액세스 항목을 만든다.
#   eks-temp-access.sh close  — 임시 액세스 항목을 지우고 허용 목록을 Secret 의 주소(두 사람 /32)로 되돌린다.
#
# - 평소(이 스크립트 밖)에는 설계 그대로다: 엔드포인트는 두 사람 /32 만, CI 역할에는 액세스 항목이 없다(설계 4.1 · 5.6 16번).
# - close 는 워크플로의 always() 단계에서 부른다 — 앞 단계가 실패해도 되돌린다. 클러스터가 이미 없으면 할 일이 없다.
# - 러너 IP 는 로그에서 가린다(::add-mask::). 공개 저장소라 주소 · ARN 을 찍지 않는다.
# - 운영 단계로 넘어가면 이 스크립트와 부르는 단계를 지운다(#93 「되돌리는 조건」).
#
# 필요한 환경 변수:
#   CLUSTER     — 클러스터 이름(aws-lab-dev)
#   ROLE_ARN    — 액세스 항목을 줄 역할(GitHubActionsApply, Secret AWS_APPLY_ROLE_ARN)
#   BASE_CIDRS  — 평소 허용 주소 JSON 배열(Secret TF_VAR_CLUSTER_PUBLIC_ACCESS_CIDRS)
#   KUBECONFIG  — open 이 kubeconfig 를 쓸 파일
set -euo pipefail

cmd=${1:?usage: eks-temp-access.sh open|close}
: "${CLUSTER:?}" "${ROLE_ARN:?}"
# Secret 이 없으면 open 은 처음부터 하지 않았다(워크플로가 막음) — close 는 되돌릴 기준도, 되돌릴 것도 없다.
if [ -z "${BASE_CIDRS:-}" ]; then
  [ "$cmd" = close ] && { echo "BASE_CIDRS 없음 — 임시 허용을 열지 않았으므로 되돌릴 것 없음"; exit 0; }
  echo "::error::BASE_CIDRS(Secret TF_VAR_CLUSTER_PUBLIC_ACCESS_CIDRS)가 없습니다."; exit 1
fi

ADMIN_POLICY="arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
base_csv=$(jq -r 'join(",")' <<< "$BASE_CIDRS")

summary() { echo "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }

cluster_exists() {
  aws eks describe-cluster --name "$CLUSTER" --query cluster.status --output text > /dev/null 2>&1
}

current_cidrs() {
  aws eks describe-cluster --name "$CLUSTER" --query 'cluster.resourcesVpcConfig.publicAccessCidrs' --output json
}

# 엔드포인트 설정 변경은 비동기다 — 업데이트가 끝날 때까지 기다린다(보통 몇 분).
wait_update() {
  local id=$1 status
  for _ in $(seq 1 80); do
    status=$(aws eks describe-update --name "$CLUSTER" --update-id "$id" --query update.status --output text)
    case "$status" in
      Successful) return 0 ;;
      Failed | Cancelled) echo "::error::엔드포인트 허용 목록 변경이 $status"; return 1 ;;
    esac
    sleep 15
  done
  echo "::error::엔드포인트 허용 목록 변경 대기 시간 초과(20분)"
  return 1
}

# 진행 중인 다른 업데이트가 있으면 update-cluster-config 가 거부된다 → 잠시 기다렸다 다시 시도한다.
set_cidrs() {
  local csv=$1 id
  for _ in $(seq 1 20); do
    if id=$(aws eks update-cluster-config --name "$CLUSTER" \
      --resources-vpc-config "endpointPublicAccess=true,publicAccessCidrs=$csv" \
      --query update.id --output text 2> "${RUNNER_TEMP:-/tmp}/eks-update.err"); then
      wait_update "$id"
      return
    fi
    grep -q 'ResourceInUseException' "${RUNNER_TEMP:-/tmp}/eks-update.err" || {
      grep -oE '\(([A-Za-z]+Exception)\)' "${RUNNER_TEMP:-/tmp}/eks-update.err" || true
      echo "::error::update-cluster-config 실패"
      return 1
    }
    sleep 30
  done
  echo "::error::다른 클러스터 업데이트가 끝나지 않아 허용 목록을 바꾸지 못함"
  return 1
}

case "$cmd" in
  open)
    cluster_exists || { echo "::error::클러스터 $CLUSTER 가 없습니다(20-cluster 가 먼저)."; exit 1; }

    ip=$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "::error::러너 공인 IP 를 확인하지 못함"; exit 1; }
    echo "::add-mask::$ip"
    echo "::add-mask::$ip/32"

    if jq -e --arg c "$ip/32" 'index($c) != null' <<< "$(current_cidrs)" > /dev/null; then
      echo "허용 목록에 러너 주소가 이미 있음"
    else
      echo "엔드포인트 허용 목록에 러너 /32 추가(기존 주소 유지) — 반영까지 기다림"
      set_cidrs "$base_csv,$ip/32"
    fi

    if aws eks describe-access-entry --cluster-name "$CLUSTER" --principal-arn "$ROLE_ARN" > /dev/null 2>&1; then
      echo "임시 액세스 항목이 이미 있음(앞 실행이 지우지 못한 것) — 그대로 씀"
    else
      aws eks create-access-entry --cluster-name "$CLUSTER" --principal-arn "$ROLE_ARN" --type STANDARD > /dev/null
    fi
    aws eks associate-access-policy --cluster-name "$CLUSTER" --principal-arn "$ROLE_ARN" \
      --policy-arn "$ADMIN_POLICY" --access-scope type=cluster > /dev/null

    aws eks update-kubeconfig --name "$CLUSTER" --kubeconfig "${KUBECONFIG:?}" > /dev/null

    # 액세스 항목 반영에는 몇 초가 걸린다 — 실제로 관리 권한이 생길 때까지 기다린다.
    for _ in $(seq 1 20); do
      if [ "$(kubectl auth can-i '*' '*' --all-namespaces 2> /dev/null)" = "yes" ]; then
        echo "EKS API 접근 확인(임시 허용)"
        summary "| EKS API | 🔓 임시 허용 — 러너 /32 · 적용 역할 액세스 항목(#93) |"
        exit 0
      fi
      sleep 15
    done
    echo "::error::임시 허용 뒤에도 EKS API 관리 권한이 확인되지 않음"
    exit 1
    ;;

  close)
    if ! cluster_exists; then
      echo "클러스터 없음 — 되돌릴 것 없음"
      summary "| EKS API | 🔒 클러스터 없음 — 되돌릴 것 없음 |"
      exit 0
    fi

    if aws eks describe-access-entry --cluster-name "$CLUSTER" --principal-arn "$ROLE_ARN" > /dev/null 2>&1; then
      aws eks delete-access-entry --cluster-name "$CLUSTER" --principal-arn "$ROLE_ARN"
      echo "임시 액세스 항목 삭제"
    fi

    if [ "$(jq -cS 'sort' <<< "$(current_cidrs)")" != "$(jq -cS 'sort' <<< "$BASE_CIDRS")" ]; then
      echo "엔드포인트 허용 목록을 두 사람 주소로 되돌림 — 반영까지 기다림"
      set_cidrs "$base_csv"
    fi

    summary "| EKS API | 🔒 임시 허용 되돌림 — 액세스 항목 없음 · 허용 목록 원래대로 |"
    ;;

  *)
    echo "usage: eks-temp-access.sh open|close" >&2
    exit 2
    ;;
esac
