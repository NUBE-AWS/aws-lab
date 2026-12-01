{{/*
netbox.env — 웹 · 작업자가 함께 쓰는 환경 변수(netbox-docker configuration.py 가 읽는 이름).
YAML 앵커는 문서(---)를 넘어 참조할 수 없어 Helm define 으로 둔다.
POD_IP 를 ALLOWED_HOSTS 보다 먼저 둔다 — $(POD_IP) 는 앞에 정의된 변수만 풀린다.
*/}}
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
