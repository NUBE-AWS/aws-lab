{{/*
netbox.env — 웹 · 작업자가 함께 쓰는 환경 변수(netbox-docker configuration.py 가 읽는 이름).
YAML 앵커는 문서(---)를 넘어 참조할 수 없어 Helm define 으로 둔다.
POD_IP 를 ALLOWED_HOSTS 보다 먼저 둔다 — $(POD_IP) 는 앞에 정의된 변수만 풀린다.
*/}}
{{/*
보안 설정(#137 하드닝) — 웹 · 작업자 공통. 2026-12-01 같은 설정의 임시 파드로 확인: uid 999 로 기동, /login/ 200,
루트 파일 시스템 쓰기 거부, 미디어 볼륨 쓰기 가능(fsGroup).
- 이미지 안의 사용자 netbox(UID 999)로 실행한다(이미지 기본은 root).
- fsGroup 999: 미디어 PVC 를 이 그룹이 쓸 수 있게 한다(볼륨이 root 소유로 만들어짐).
- 루트 파일 시스템 읽기 전용 — 쓰는 곳은 /tmp(granian.pid)와 미디어뿐이라 /tmp 는 emptyDir 로 준다.
*/}}
{{- define "netbox.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 999
runAsGroup: 999
fsGroup: 999
seccompProfile: {type: RuntimeDefault}
{{- end -}}

{{- define "netbox.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities: {drop: [ALL]}
{{- end -}}

{{- define "netbox.env" -}}
- name: POD_IP
  valueFrom:
    fieldRef: {fieldPath: status.podIP}
- {name: DB_HOST, value: {{ required "dbAddress 가 비어 있습니다(루트 값)" .Values.dbAddress | quote }}}
- {name: DB_NAME, value: netbox}
- {name: DB_USER, value: netbox}
- {name: DB_SSLMODE, value: verify-full}
- {name: PGSSLROOTCERT, value: /etc/rds-ca/rds-ca-ap-northeast-2.pem}
- {name: REDIS_HOST, value: redis}
- {name: REDIS_CACHE_HOST, value: redis-cache}
- {name: ALLOWED_HOSTS, value: "netbox.aws.nube.it.kr $(POD_IP)"}
- {name: SKIP_SUPERUSER, value: "true"}
{{- end -}}
