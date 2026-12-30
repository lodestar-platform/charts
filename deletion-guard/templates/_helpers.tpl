{{- define "deletion-guard.label" -}}lodestar-platform.github.io/protected{{- end -}}
{{- define "deletion-guard.approved" -}}lodestar-platform.github.io/delete-approved{{- end -}}
{{- define "deletion-guard.approvedAt" -}}lodestar-platform.github.io/delete-approved-at{{- end -}}

{{- define "deletion-guard.labels" -}}
app.kubernetes.io/name: deletion-guard
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: admission
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* "group/version/resource" of each kind whose approvals the job ends. */}}
{{- define "deletion-guard.kinds" -}}
{{- $kinds := list "/v1/namespaces" "/v1/persistentvolumeclaims" "apiextensions.k8s.io/v1/customresourcedefinitions" "apps/v1/deployments" "apps/v1/statefulsets" "argoproj.io/v1alpha1/applications" "argoproj.io/v1alpha1/appprojects" -}}
{{- range .Values.extraKinds -}}
{{- $kinds = append $kinds (printf "%s/%s/%s" .group .version .resource) -}}
{{- end -}}
{{- toJson (uniq $kinds) -}}
{{- end -}}

{{/* The variables that the rules on approvals read. */}}
{{- define "deletion-guard.variables" -}}
- name: labels
  expression: "object != null && has(object.metadata.labels) ? object.metadata.labels : {}"
- name: oldLabels
  expression: "oldObject != null && has(oldObject.metadata.labels) ? oldObject.metadata.labels : {}"
- name: annotations
  expression: "object != null && has(object.metadata.annotations) ? object.metadata.annotations : {}"
- name: oldAnnotations
  expression: "oldObject != null && has(oldObject.metadata.annotations) ? oldObject.metadata.annotations : {}"
{{- end -}}

{{/* An approval that stood on the object before this request. Its age is the job's to judge: CEL has no clock. */}}
{{- define "deletion-guard.hasApproval" -}}
- name: approved
  expression: >-
    oldObject != null
    && '{{ include "deletion-guard.approved" . }}' in variables.oldAnnotations
    && variables.oldAnnotations['{{ include "deletion-guard.approved" . }}'] == oldObject.metadata.uid
    && '{{ include "deletion-guard.approvedAt" . }}' in variables.oldAnnotations
    && variables.oldAnnotations['{{ include "deletion-guard.approvedAt" . }}'].matches('^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')
{{- end -}}

{{/*
Who may set or change the two annotations, and in which form. `new` is an expression that is true when this request
is the first one that the rule covers: annotations that are there already then count as set.
*/}}
{{- define "deletion-guard.setters" -}}
{{- $root := .root -}}
{{- range $key := list (include "deletion-guard.approved" $root) (include "deletion-guard.approvedAt" $root) }}
- expression: >-
    {{ $.guard }}!('{{ $key }}' in variables.annotations)
    || (!({{ $.new }}) && '{{ $key }}' in variables.oldAnnotations
      && variables.oldAnnotations['{{ $key }}'] == variables.annotations['{{ $key }}'])
    || request.userInfo.username in {{ $root.Values.approvers.users | default list | toJson }}
    || (has(request.userInfo.groups) && request.userInfo.groups.exists(g, g in {{ $root.Values.approvers.groups | default list | toJson }}))
  message: "deletion-guard: only an approver may set {{ $key }}"
{{- end }}
{{- $at := include "deletion-guard.approvedAt" $root }}
- expression: >-
    {{ .guard }}!('{{ $at }}' in variables.annotations)
    || ('{{ $at }}' in variables.oldAnnotations && variables.oldAnnotations['{{ $at }}'] == variables.annotations['{{ $at }}'])
    || (variables.annotations['{{ $at }}'].matches('^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')
      && timestamp(variables.annotations['{{ $at }}']) > timestamp('2000-01-01T00:00:00Z'))
  message: "deletion-guard: {{ $at }} must be a time in UTC, as 2026-01-31T13:45:00Z"
{{- end -}}

{{- define "deletion-guard.binding" -}}
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: {{ .name }}
  labels:
    {{- include "deletion-guard.labels" .root | nindent 4 }}
spec:
  policyName: {{ .name }}
  validationActions: [Deny]
{{- end -}}
