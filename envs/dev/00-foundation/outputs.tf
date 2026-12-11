output "github_plan_role_arn" {
  description = "저장소 변수 AWS_ROLE_ARN 에 넣을 값(PR plan 워크플로가 수임)"
  value       = aws_iam_role.github_plan.arn
}

output "github_apply_role_arn" {
  description = "저장소 Secret AWS_APPLY_ROLE_ARN 에 넣을 값(병합 뒤 apply · 비상 끄기 워크플로가 수임)"
  value       = aws_iam_role.github_apply.arn
}

output "eks_kms_key_arn" {
  description = "EKS Secret 봉투 암호화 키 — 20-cluster 가 terraform_remote_state 로 읽는다(이름을 바꾸지 말 것, #26)"
  value       = aws_kms_key.eks.arn
}

output "alerts_topic_arn" {
  description = "경보 SNS 주제 — CloudWatch 경보 · Budgets 가 여기로 보낸다"
  value       = aws_sns_topic.alerts.arn
}

output "cache_prefixes" {
  description = "쓰는 중인 ECR pull-through cache 접두어 — 20-cluster 노드 역할 권한(repository/<접두어>/*) · 차트 values 와 같아야 한다(#27)"
  value       = concat(keys(var.cache_prefixes), var.enable_ghcr_rule ? ["ghcr"] : [])
}

output "cluster_admins_group_name" {
  description = "EKS 클러스터 관리자 그룹 이름 — 20-cluster 가 멤버를 조회해 액세스 항목을 만든다(#50)"
  value       = aws_iam_group.cluster_admins.name
}

output "rds_kms_key_arn" {
  description = "RDS 저장 암호화 키(alias/aws-lab-rds) — 30-data 가 terraform_remote_state 로 읽어 kms_key_id 로 넘긴다(이름을 바꾸지 말 것, #64)"
  value       = aws_kms_key.rds.arn
}

output "name_servers" {
  description = "aws.nube.it.kr 영역의 네임서버 4개 — DR 계정 nube.it.kr 영역에 aws NS 레코드로 들어가 있다(#131)"
  value       = aws_route53_zone.aws.name_servers
}

output "hosted_zone_id" {
  description = "aws.nube.it.kr 영역 ID — ACM DNS 검증 레코드와 20-cluster external-dns 역할이 읽는다(#44)"
  value       = aws_route53_zone.aws.zone_id
}

output "certificate_arn" {
  description = "Issued ACM certificate ARN for *.aws.nube.it.kr (after DNS validation). Read by 25-addons (#94)."
  value       = aws_acm_certificate_validation.aws_wildcard.certificate_arn
}

output "cognito_user_pool_arn" {
  description = "Cognito 사용자 풀 ARN — ALB 인증 동작에 쓴다. 25-addons 가 읽는다(#44)"
  value       = aws_cognito_user_pool.apps.arn
}

output "cognito_client_id" {
  description = "ALB 앱 클라이언트 ID(비밀 아님). 클라이언트 비밀은 출력하지 않는다. 25-addons 가 읽는다(#44)"
  value       = aws_cognito_user_pool_client.alb.id
}

output "cognito_domain" {
  description = "Cognito 사용자 풀 도메인 접두어 — 25-addons 가 읽는다(#44)"
  value       = aws_cognito_user_pool_domain.apps.domain
}

output "app_secret_names" {
  description = "업무 앱 빈 비밀 이름(app-secrets.tf, #80) — ExternalSecret 의 key · db-account Job 의 대상. 값은 Terraform 밖"
  value       = { for k, s in aws_secretsmanager_secret.app : k => s.name }
}

output "alarm_graphs_topic_arn" {
  description = "경보 그래프 SNS 주제(#209) — CloudWatch 경보가 aws-lab-alerts 와 함께 보낸다(Chatbot → Slack 그래프). 30-data 가 읽는다"
  value       = aws_sns_topic.alarm_graphs.arn
}

output "human_view_role_arn" {
  description = "읽기 역할 aws-lab-view — 각자 ~/.aws/config 의 role_arn 에 넣는다(#82). 계정 ID 가 들어 있어 공개 저장소에 적지 않는다"
  value       = aws_iam_role.human_view.arn
}

output "human_admin_role_arn" {
  description = "관리 역할 aws-lab-admin(세션 1시간) — 각자 ~/.aws/config 의 role_arn 에 넣는다(#82)"
  value       = aws_iam_role.human_admin.arn
}
