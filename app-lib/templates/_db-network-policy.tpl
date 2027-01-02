{{- define "app-lib.db-network-policy" -}}
{{/*
   Restricts ingress to the PostgreSQL pods: backend + migration pods of this release, in the release's own
   namespace, by its name. A label that several namespaces share would let another app's pods in: whoever
   writes a pod also chooses its labels.
*/}}
{{- if .Values.postgresql.enabled }}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ include "app-lib.fullname" . }}-postgresql-access
  namespace: {{ include "app-lib.dbNamespace" . }}
  labels:
{{- include "app-lib.labels" . | nindent 4 }}
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/component: postgresql
      app.kubernetes.io/instance: {{ .Release.Name }}
  policyTypes:
    - Ingress
  ingress:
    # Backend pods from the app namespace.
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: {{ .Release.Namespace }}
          podSelector:
            matchLabels:
              app.kubernetes.io/component: backend
              app.kubernetes.io/instance: {{ .Release.Name }}
      ports:
        - protocol: TCP
          port: {{ include "app-lib.dbPort" . }}
    # Migration Job pods from the app namespace.
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: {{ .Release.Namespace }}
          podSelector:
            matchLabels:
              app.kubernetes.io/component: migration
              app.kubernetes.io/instance: {{ .Release.Name }}
      ports:
        - protocol: TCP
          port: {{ include "app-lib.dbPort" . }}
{{- if .Values.postgresql.backup.enabled }}
    # The backup and verify jobs of this release, in this (the database) namespace.
    - from:
        - podSelector:
            matchExpressions:
              - key: app.kubernetes.io/component
                operator: In
                values: [backup, backup-verification]
            matchLabels:
              app.kubernetes.io/instance: {{ .Release.Name }}
      ports:
        - protocol: TCP
          port: {{ include "app-lib.dbPort" . }}
{{- end }}
{{- if .Values.postgresql.backup.enabled }}
---
# The backup and verify Pods of this release: nothing connects to them, and they reach PostgreSQL and
# DNS only (the dump goes to their volume).
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ include "app-lib.fullname" . }}-pg-backup-access
  namespace: {{ include "app-lib.dbNamespace" . }}
  labels:
{{- include "app-lib.labels" . | nindent 4 }}
spec:
  podSelector:
    matchExpressions:
      - key: app.kubernetes.io/component
        operator: In
        values: [backup, backup-verification]
    matchLabels:
      app.kubernetes.io/instance: {{ .Release.Name }}
  policyTypes:
    - Ingress
    - Egress
  egress:
    - to:
        - podSelector:
            matchLabels:
              app.kubernetes.io/component: postgresql
              app.kubernetes.io/instance: {{ .Release.Name }}
      ports:
        - protocol: TCP
          port: {{ include "app-lib.dbPort" . }}
{{- include "app-lib.dnsEgress" . | nindent 4 }}
{{- end }}
{{- end }}
{{- end -}}
