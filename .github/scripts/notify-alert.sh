#!/usr/bin/env bash
# 워크플로가 스스로 경보 주제 aws-lab-alerts 로 알린다(#203).
#
#   notify-alert.sh ci-failure        — 이 실행이 실패했다(수동 UP · 병합 apply · emergency-down · 야간 점검)
#   notify-alert.sh nightly-leftover  — 야간 점검이 과금 자원을 찾았다(종류 · 개수만)
#   --dry-run 을 붙이면 발행하지 않고 메시지 JSON 만 출력한다(로컬 확인용, AWS 자격 증명 불필요).
#
# 흐름: 이 스크립트 → SNS aws-lab-alerts → 원문 메일 + 경보 요약 Lambda(→ 요약 메일 · Slack).
# 메시지 모양은 Lambda(envs/dev/00-foundation/lambda/alert_summary/index.py)의 허용 목록과 같아야 한다:
#   {"detail-type": "aws-lab CI Failure" | "aws-lab Nightly Leftover", "source": "aws-lab.ci" | "aws-lab.nightly", "detail": {...}}
#
# 보안
# - GitHub 값(브랜치 · 워크플로 이름 등)은 환경 변수로만 받아 jq --arg 로 조립한다 — 셸 · JSON 주입 없음,
#   워크플로의 run 안에 ${{ }} 를 직접 쓰지 않는다(zizmor template-injection).
# - 주제 ARN 은 세션의 계정으로 조합한다 — 코드에 계정 ID 를 적지 않고, ARN · 계정을 로그에 찍지 않는다.
# - 자원 ID · 주소는 보내지 않는다(이슈에만). 링크는 이 실행 기록 · 이슈 주소(공개 저장소)뿐.
# - 알림 실패가 워크플로의 다른 단계를 막지 않게, 부르는 쪽에서 continue-on-error 로 둔다.
#
# 환경 변수(GitHub 가 주는 것): GITHUB_WORKFLOW · GITHUB_EVENT_NAME · GITHUB_REF_NAME · GITHUB_SERVER_URL ·
#   GITHUB_REPOSITORY · GITHUB_RUN_ID · GITHUB_RUN_ATTEMPT · GITHUB_JOB
# 선택: GH_TOKEN(actions: read — 실패한 단계 이름 찾기), AWS_REGION, ISSUE_URL, COUNTS_JSON(nightly-leftover)
set -euo pipefail

kind=${1:?usage: notify-alert.sh ci-failure|nightly-leftover [--dry-run]}
dry=${2:-}
region=${AWS_REGION:-ap-northeast-2}
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
run_url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:?}/actions/runs/${GITHUB_RUN_ID:?}"

# 실패한 단계 이름 — 이 실행 · 이 job 의 단계 중 conclusion 이 failure 인 첫 번째. 못 찾으면 unknown.
failed_step() {
  local name="${GITHUB_JOB:-}"
  [ -n "${GH_TOKEN:-}" ] || { echo unknown; return; }
  gh api "repos/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}/attempts/${GITHUB_RUN_ATTEMPT:-1}/jobs" \
    --jq "[.jobs[] | select(.name == \"${name}\" or .status == \"in_progress\") | .steps[]? | select(.conclusion == \"failure\") | .name][0] // \"unknown\"" \
    2> /dev/null || echo unknown
}

case "$kind" in
  ci-failure)
    msg=$(jq -cn \
      --arg workflow "${GITHUB_WORKFLOW:-}" \
      --arg event "${GITHUB_EVENT_NAME:-}" \
      --arg branch "${GITHUB_REF_NAME:-}" \
      --arg step "$(failed_step)" \
      --arg time "$now" \
      --arg run_url "$run_url" \
      '{"detail-type": "aws-lab CI Failure", source: "aws-lab.ci",
        detail: {workflow: $workflow, event: $event, branch: $branch, failed_step: $step, time: $time, run_url: $run_url}}')
    subject="[aws-lab] CI failure: ${GITHUB_WORKFLOW:-workflow}"
    ;;
  nightly-leftover)
    counts=${COUNTS_JSON:-"{}"}
    # 종류 · 개수만(정수) — 그 밖의 값이 섞여 있으면 버린다(Lambda 도 한 번 더 거른다).
    counts=$(jq -c 'with_entries(select((.key | test("^[a-z0-9-]{1,40}$")) and (.value | type == "number")))' <<< "$counts")
    msg=$(jq -cn \
      --argjson counts "$counts" \
      --arg time "$now" \
      --arg issue_url "${ISSUE_URL:-}" \
      --arg run_url "$run_url" \
      '{"detail-type": "aws-lab Nightly Leftover", source: "aws-lab.nightly",
        detail: ({counts: $counts, time: $time, run_url: $run_url} + (if $issue_url == "" then {} else {issue_url: $issue_url} end))}')
    subject="[aws-lab] nightly check: billable resources left"
    ;;
  *)
    echo "::error::알 수 없는 종류: $kind" >&2
    exit 2
    ;;
esac

if [ "$dry" = "--dry-run" ]; then
  printf '%s\n' "$msg"
  exit 0
fi

account=$(aws sts get-caller-identity --query Account --output text)
topic="arn:aws:sns:${region}:${account}:aws-lab-alerts"
aws sns publish --region "$region" --topic-arn "$topic" --subject "$subject" --message "$msg" --query MessageId --output text > /dev/null
echo "경보 발행: $kind" # ARN · 계정은 찍지 않는다
