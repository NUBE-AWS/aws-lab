variable "region" {
  description = "자원을 만들 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "tags" {
  description = "모든 자원에 붙일 공통 태그(비용을 프로젝트·스택별로 보기 위함)"
  type        = map(string)
  default = {
    Project     = "aws-lab"
    Environment = "dev"
    ManagedBy   = "terraform"
  }
}

# 이 저장소는 GitHub OIDC immutable subject claim 을 쓴다(2026-07-15 이후 만든 저장소 기본값).
# 토큰 sub 가 repo:<조직>@<조직 ID>/<저장소>@<저장소 ID>:<문맥> 형식이라 ID 까지 넣어야 한다.
# 확인: gh api repos/NUBE-AWS/aws-lab/actions/oidc/customization/sub → sub_claim_prefix
# 조직 · 저장소 ID 는 공개 정보다.
variable "github_sub_prefix" {
  description = "CI 역할을 받을 수 있는 저장소의 OIDC sub 접두어(sub_claim_prefix 값)"
  type        = string
  default     = "repo:NUBE-AWS@361035027/aws-lab@1471481146"
}

# 경보 요약 Lambda(#173)가 부르는 Claude 모델. 작은 모델로 충분하다(경보 하나 · 출력 600토큰 상한).
variable "alert_summary_model" {
  description = "경보 요약에 쓸 Claude 모델 ID"
  type        = string
  default     = "claude-haiku-5-5"
}

# 경보 그래프 Slack 채널(#209, chatbot.tf) — 기본값 없음: 값이 없으면 plan 이 멈춘다(빈 값으로 채널 설정을 지우지 않게).
variable "slack_team_id" {
  description = "Chatbot 이 쓸 Slack 워크스페이스 ID(T…, #209). 공개 저장소에 적지 않는다 — Secret TF_VAR_SLACK_TEAM_ID · 로컬 *.auto.tfvars"
  type        = string
  validation {
    condition     = can(regex("^T[A-Z0-9]{6,20}$", var.slack_team_id))
    error_message = "Slack 워크스페이스 ID 는 T 로 시작하는 대문자 · 숫자입니다(값은 출력하지 않음)."
  }
}

variable "slack_graph_channel_id" {
  description = "경보 그래프를 받을 Slack 채널 ID(C…, #209 — 운영 채널). Secret TF_VAR_SLACK_GRAPH_CHANNEL_ID · 로컬 *.auto.tfvars"
  type        = string
  validation {
    condition     = can(regex("^[CG][A-Z0-9]{6,20}$", var.slack_graph_channel_id))
    error_message = "Slack 채널 ID 는 C(공개) 또는 G(비공개)로 시작하는 대문자 · 숫자입니다(값은 출력하지 않음)."
  }
}
