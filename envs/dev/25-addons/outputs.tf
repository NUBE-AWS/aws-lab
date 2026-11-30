output "argocd_namespace" {
  description = "Argo CD 가 설치된 네임스페이스(확인 명령에서 쓴다)"
  value       = helm_release.argocd.namespace
}

output "root_application_name" {
  description = "루트 Application 이름 — kubectl -n argocd get application root 로 상태를 본다"
  value       = "root"
}
