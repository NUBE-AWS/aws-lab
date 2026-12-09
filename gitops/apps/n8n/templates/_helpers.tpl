{{/*
n8n.env — 워크플로 가져오기(initContainer)와 본 컨테이너가 함께 쓰는 환경 변수(#167, n8n 2.49.9 소스 · 공식 문서로 확인).
- 비밀은 모두 파일로(<변수>_FILE — n8n 설정 전체가 지원): 환경 변수 · 프로세스 정보에 값이 없다.
- DB: PostgreSQL + TLS. SSL_CA 는 경로가 아니라 내용을 받으므로 SSL_CA_FILE 로 준다. REJECT_UNAUTHORIZED 기본 true +
  pg 가 servername 을 넣어 서버 인증서 · 호스트 이름까지 확인(verify-full 상당).
- 바깥 호출 끄기(#145 교훈 · 공식 「isolate n8n」 문서): 텔레메트리 · 버전 알림 · 템플릿 · 배너 · 개인화 · 커뮤니티 노드
  (start 가 초기화를 기다림) · 라이선스 자동 갱신 · MCP 서버 목록 모듈.
- 바이너리 데이터는 DB 에(기본 filesystem 은 ~/.n8n — 이 파드는 emptyDir 이라 재시작 때 사라짐).
*/}}
{{- define "n8n.env" -}}
- {name: DB_TYPE, value: postgresdb}
- {name: DB_POSTGRESDB_HOST, value: {{ required "dbAddress 가 비어 있습니다(루트 값)" .Values.dbAddress | quote }}}
- {name: DB_POSTGRESDB_PORT, value: "5432"}
- {name: DB_POSTGRESDB_DATABASE, value: n8n}
- {name: DB_POSTGRESDB_USER, value: n8n}
- {name: DB_POSTGRESDB_PASSWORD_FILE, value: /run/secrets/n8n/db_password}
- {name: DB_POSTGRESDB_SSL_ENABLED, value: "true"}
- {name: DB_POSTGRESDB_SSL_CA_FILE, value: /etc/rds-ca/rds-ca-ap-northeast-2.pem}
- {name: DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED, value: "true"}
- {name: N8N_ENCRYPTION_KEY_FILE, value: /run/secrets/n8n/encryption_key}
- {name: N8N_DEFAULT_BINARY_DATA_MODE, value: database}
- {name: GENERIC_TIMEZONE, value: Asia/Seoul}
- {name: TZ, value: Asia/Seoul}
- {name: N8N_DIAGNOSTICS_ENABLED, value: "false"}
- {name: N8N_DIAGNOSTICS_CONFIG_FRONTEND, value: ""}
- {name: N8N_DIAGNOSTICS_CONFIG_BACKEND, value: ""}
- {name: N8N_VERSION_NOTIFICATIONS_ENABLED, value: "false"}
- {name: N8N_VERSION_NOTIFICATIONS_WHATS_NEW_ENABLED, value: "false"}
- {name: N8N_TEMPLATES_ENABLED, value: "false"}
- {name: N8N_DYNAMIC_BANNERS_ENABLED, value: "false"}
- {name: N8N_HIRING_BANNER_ENABLED, value: "false"}
- {name: N8N_PERSONALIZATION_ENABLED, value: "false"}
- {name: EXTERNAL_FRONTEND_HOOKS_URLS, value: ""}
- {name: N8N_COMMUNITY_PACKAGES_ENABLED, value: "false"}
- {name: N8N_LICENSE_AUTO_RENEW_ENABLED, value: "false"}
# MCP 서버 목록을 api.n8n.io 에서 받는 모듈 — 기동 뒤 시간 초과(6초) 오류로 확인(2026-12-01). 쓰지 않는 기능이라 끈다.
- {name: N8N_DISABLED_MODULES, value: mcp-registry}
# AWS 시스템 자격 증명(#257) — 「AWS (Assume Role)」 자격 증명의 Use System Credentials 가 파드의 Pod Identity 자격 증명으로
# STS AssumeRole 을 하게 한다(기본 꺼짐, n8n 2.49.9 @n8n/config security.config). 파드 역할은 알림 역할로 바꾸는 것만 할 수 있다.
- {name: N8N_AWS_SYSTEM_CREDENTIALS_ACCESS_ENABLED, value: "true"}
{{- end -}}

{{/*
ecrRegistry(<계정 ID>.dkr.ecr.<리전>.amazonaws.com)에서 계정 ID · 리전을 꺼낸다(#257). 계정 ID 를 Git 에 적지 않기 위해.
*/}}
{{- define "n8n.awsAccount" -}}
{{- index (splitList "." (required "ecrRegistry 가 비어 있습니다(루트 값)" .Values.ecrRegistry)) 0 -}}
{{- end -}}
{{- define "n8n.awsRegion" -}}
{{- index (splitList "." (required "ecrRegistry 가 비어 있습니다(루트 값)" .Values.ecrRegistry)) 3 -}}
{{- end -}}
{{- define "n8n.notifyRoleArn" -}}
arn:aws:iam::{{ include "n8n.awsAccount" . }}:role/{{ .Values.notify.roleName }}
{{- end -}}
{{- define "n8n.alertsTopicArn" -}}
arn:aws:sns:{{ include "n8n.awsRegion" . }}:{{ include "n8n.awsAccount" . }}:{{ .Values.notify.topicName }}
{{- end -}}

{{- define "n8n.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
fsGroup: 1000
seccompProfile: {type: RuntimeDefault}
{{- end -}}

{{- define "n8n.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities: {drop: [ALL]}
{{- end -}}
