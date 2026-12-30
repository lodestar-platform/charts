#!/usr/bin/env bash
# The chart deletion-guard on a throwaway kind cluster, charts-proof: what it refuses, what still works, the job that
# ends approvals, that each rule is needed, and how long the policies take to act. Not run by CI.
# Needs docker, kind, kubectl, helm and yq (mikefarah). Takes about 8 minutes.
#
# Env: HELM (default helm). KEEP_KUBECONFIG=<file>: keep the cluster and write its kubeconfig there; a later run with
# the same file uses that cluster again. The script deletes only a cluster that it made and was not told to keep.
# The expressions and patches in single quotes are data for kubectl and yq.
# shellcheck disable=SC2016
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
HELM="${HELM:-helm}"
CLUSTER=charts-proof
NODE_IMAGE="${NODE_IMAGE:-kindest/node:v1.36.1@sha256:3489c7674813ba5d8b1a9977baea8a6e553784dab7b84759d1014dbd78f7ebd5}"
P=lodestar-platform.github.io
L="${P}/protected"
S="${P}/verify-images"
JOB_USER=system:serviceaccount:deletion-guard:deletion-guard
tmp="$(mktemp -d)"
export KUBECONFIG="${KEEP_KUBECONFIG:-${tmp}/kubeconfig}"
made=""
failures=0
passes=0
quiet=""

cleanup() {
  [[ -z "${made}" || -n "${KEEP_KUBECONFIG:-}" ]] || kind delete cluster --name "${CLUSTER}" --kubeconfig "${KUBECONFIG}"
  rm -rf "${tmp}"
}
trap cleanup EXIT

k() { kubectl --context "kind-${CLUSTER}" "$@"; }
h() { "${HELM}" --kube-context "kind-${CLUSTER}" "$@"; }
as_approver() { k --as=approver "$@"; }
as_other() { k --as=other "$@"; }
as_job() { k --as="${JOB_USER}" "$@"; }

ok() {
  passes=$((passes + 1))
  [[ -n "${quiet}" ]] || echo "ok    $1"
}
bad() {
  failures=$((failures + 1))
  echo "FAIL  $1: ${2//$'\n'/ }" | cut -c1-400
}
# refused NAME COMMAND...: fails, and the policy is the reason.
refused() {
  local name="$1" out
  shift
  if out="$("$@" 2>&1)"; then bad "${name}" "accepted: ${out}"; elif [[ "${out}" == *deletion-guard* ]]; then ok "${name}"; else bad "${name}" "${out}"; fi
}
allowed() {
  local name="$1" out
  shift
  if out="$("$@" 2>&1)"; then ok "${name}"; else bad "${name}" "${out}"; fi
}
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
ago() { date -u -d "@$(($(date +%s) - $1))" +%Y-%m-%dT%H:%M:%SZ; }
uid() { k get "$@" -o jsonpath='{.metadata.uid}'; }
# approve TIME KIND NAME [-n NS]: what `make approve-delete` does.
approve() {
  local time="$1"
  shift
  as_approver annotate "$@" --overwrite "${P}/delete-approved=$(uid "$@")" "${P}/delete-approved-at=${time}" >/dev/null
}
annotation() { k get "${@:2}" -o json | yq -p json ".metadata.annotations.\"${P}/$1\" // \"\""; }
render() { "${HELM}" template deletion-guard ./deletion-guard -n deletion-guard -f "${tmp}/values.yaml"; }
policies() { render | yq 'select(.kind == "ValidatingAdmissionPolicy" or .kind == "ValidatingAdmissionPolicyBinding")'; }
ms() { date +%s%3N; }
# until_is refused|allowed: polls a dry-run deletion of the canary; prints the milliseconds that passed.
until_is() {
  local start state
  start="$(ms)"
  while :; do
    if k -n guarded delete configmap keep --dry-run=server >/dev/null 2>&1; then state=allowed; else state=refused; fi
    [[ "${state}" != "$1" ]] || break
    (($(ms) - start < 60000)) || {
      echo "over 60000"; return 1
    }
    sleep 0.1
  done
  echo $(($(ms) - start))
}

cat >"${tmp}/values.yaml" <<VALUES
approvers:
  users: [approver]
switches:
  deployments:
    - {namespace: kyverno, name: admission}
    - {namespace: kyverno, name: background}
  namespaceLabel: ${S}
VALUES

clusters="$(kind get clusters 2>/dev/null)"
if grep -qx "${CLUSTER}" <<<"${clusters}"; then
  [[ -n "${KEEP_KUBECONFIG:-}" && -s "${KEEP_KUBECONFIG}" ]] || {
    echo "the cluster ${CLUSTER} exists and this run did not make it" >&2; exit 2
  }
else
  cat >"${tmp}/kind.yaml" <<'KIND'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes: [{role: control-plane}, {role: worker}, {role: worker}]
KIND
  made=1
  kind create cluster --name "${CLUSTER}" --image "${NODE_IMAGE}" --config "${tmp}/kind.yaml" --kubeconfig "${KUBECONFIG}" --wait 180s
fi
k version 2>/dev/null | grep Server

# ---- fixtures, made before the policies are there ----
# Stand-ins for the CRDs of Argo CD (the policy reads only group, resource and finalizers).
crd() {
  cat <<CRD
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata: {name: $1.$2}
spec:
  group: $2
  scope: Namespaced
  names: {plural: $1, kind: $3}
  versions:
    - name: v1alpha1
      served: true
      storage: true
      schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}
CRD
}
{
  crd applications argoproj.io Application
  echo ---
  crd appprojects argoproj.io AppProject
  echo ---
  crd widgets example.test Widget
} | k apply -f - >/dev/null
k wait --for=condition=Established crd --all --timeout=60s >/dev/null
for ns in guarded switched switched-ok kyverno plain deletion-guard; do
  k create namespace "${ns}" --dry-run=client -o yaml | k apply -f - >/dev/null
done
k create clusterrolebinding approver --clusterrole=cluster-admin --user=approver --dry-run=client -o yaml | k apply -f - >/dev/null
k create clusterrolebinding other --clusterrole=cluster-admin --user=other --dry-run=client -o yaml | k apply -f - >/dev/null
h uninstall deletion-guard -n deletion-guard --ignore-not-found --wait >/dev/null

cat >"${tmp}/keep.yaml" <<YAML
apiVersion: v1
kind: ConfigMap
metadata: {name: keep, namespace: guarded, labels: {${L}: "true"}}
data: {a: "1"}
YAML
sed "s/, labels: {[^}]*}//" "${tmp}/keep.yaml" >"${tmp}/keep-unlabelled.yaml"
sed "s/name: keep,/name: ssa,/" "${tmp}/keep.yaml" >"${tmp}/ssa.yaml"
sed "s/name: keep,/name: ssa,/" "${tmp}/keep-unlabelled.yaml" >"${tmp}/ssa-unlabelled.yaml"
k apply -f "${tmp}/keep.yaml" >/dev/null
k apply --server-side -f "${tmp}/ssa.yaml" >/dev/null
for name in data ok wrong-uid no-time garbled; do
  cat <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: ${name}, namespace: guarded, labels: {${L}: "true"}}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Mi}}}
---
YAML
done | k apply -f - >/dev/null
k label namespace guarded "${L}=true" --overwrite >/dev/null
k label namespace switched switched-ok "${S}=true" --overwrite >/dev/null
k label crd widgets.example.test "${L}=true" --overwrite >/dev/null
for pair in Application/app AppProject/project; do
  printf 'apiVersion: argoproj.io/v1alpha1\nkind: %s\nmetadata: {name: %s, namespace: guarded, labels: {%s: "true"}}\n' \
    "${pair%/*}" "${pair#*/}" "${L}" | k apply -f - >/dev/null
done
for name in admission background; do
  k -n kyverno create deployment "${name}" --image=registry.k8s.io/pause:3.10 --replicas=2 --dry-run=client -o yaml | k apply -f - >/dev/null
done

# ---- install, and how long the policies take to act ----
h upgrade --install deletion-guard ./deletion-guard -n deletion-guard -f "${tmp}/values.yaml" >/dev/null
echo "time: after helm install returned, refused after $(until_is refused) ms"
sleep 10
k delete validatingadmissionpolicybinding -l app.kubernetes.io/instance=deletion-guard >/dev/null
echo "time: way back, bindings deleted, allowed after $(until_is allowed) ms"
policies | k apply --server-side --force-conflicts -f - >/dev/null
echo "time: bindings applied again, refused after $(until_is refused) ms"
k delete validatingadmissionpolicy,validatingadmissionpolicybinding -l app.kubernetes.io/instance=deletion-guard >/dev/null
echo "time: policies and bindings deleted, allowed after $(until_is allowed) ms"
h upgrade deletion-guard ./deletion-guard -n deletion-guard -f "${tmp}/values.yaml" >/dev/null
echo "time: helm upgrade put them back, refused after $(until_is refused) ms"
sleep 10

# Approvals for the fixtures, by the approver.
approve "$(now)" -n guarded pvc ok
approve "$(now)" namespace switched-ok
approve "$(now)" -n kyverno deployment background
as_approver -n guarded annotate pvc wrong-uid "${P}/delete-approved=$(uid -n guarded pvc data)" "${P}/delete-approved-at=$(now)" --overwrite >/dev/null
as_approver -n guarded annotate pvc no-time "${P}/delete-approved=$(uid -n guarded pvc no-time)" --overwrite >/dev/null
# A garbled time cannot be set past the policy: it is written while the approval rule is away.
k delete validatingadmissionpolicybinding deletion-guard-approval >/dev/null
sleep 10
k -n guarded annotate pvc garbled "${P}/delete-approved=$(uid -n guarded pvc garbled)" "${P}/delete-approved-at=yesterday" --overwrite >/dev/null
policies | k apply --server-side --force-conflicts -f - >/dev/null
sleep 10

# ---- what is refused (server dry runs: nothing changes, admission runs) ----
dry=--dry-run=server
merge() { k "${@:1:$#-1}" --type=merge -p "${!#}" "${dry}"; }
refusals() {
  local kind
  refused "delete a ConfigMap, as cluster-admin" k -n guarded delete configmap keep "${dry}"
  refused "delete a Namespace" k delete namespace guarded "${dry}"
  refused "delete a claim" k -n guarded delete pvc data "${dry}"
  refused "delete a CRD" k delete crd widgets.example.test "${dry}"
  for kind in application appproject; do
    refused "delete an ${kind}" k -n guarded delete "${kind}" --all "${dry}"
  done
  refused "delete --all" k -n guarded delete configmap --all "${dry}"
  refused "deletecollection" k delete --raw "/api/v1/namespaces/guarded/configmaps?dryRun=All"
  refused "label off: kubectl label" k label namespace guarded "${L}-" "${dry}"
  refused "label off: patch" merge -n guarded patch configmap keep "{\"metadata\":{\"labels\":{\"${L}\":null}}}"
  refused "label off: apply" k apply -f "${tmp}/keep-unlabelled.yaml" "${dry}"
  refused "label off: replace" k replace -f "${tmp}/keep-unlabelled.yaml" "${dry}"
  refused "label off: server-side apply" k apply --server-side -f "${tmp}/ssa-unlabelled.yaml" "${dry}"
  refused "label value changed" k label namespace guarded "${L}=false" --overwrite "${dry}"
  refused "label off: status subresource" merge patch namespace guarded --subresource=status "{\"metadata\":{\"labels\":{\"${L}\":null}}}"
  k get namespace guarded -o json | yq -p json -o json "del(.metadata.labels.\"${L}\")" >"${tmp}/finalize.json"
  refused "label off: finalize subresource" k replace --raw "/api/v1/namespaces/guarded/finalize?dryRun=All" -f "${tmp}/finalize.json"
  refused "approval set by cluster-admin who is no approver" k -n guarded annotate pvc data "${P}/delete-approved=$(uid -n guarded pvc data)" "${dry}"
  refused "approval set by another account" as_other -n guarded annotate pvc data "${P}/delete-approved=x" "${dry}"
  refused "approval time set by another account" as_other -n guarded annotate pvc data "${P}/delete-approved-at=$(now)" "${dry}"
  refused "approval time renewed by another account" as_other -n guarded annotate pvc ok --overwrite "${P}/delete-approved-at=$(ago -60)" "${dry}"
  refused "labelled object created with an approval" as_other -n guarded create -f - "${dry}" <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: new, namespace: guarded, labels: {${L}: "true"}, annotations: {${P}/delete-approved: x}}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Mi}}}
YAML
  refused "an approval set before the label counts as set" as_other -n plain label configmap early "${L}=true" "${dry}"
  refused "approval in a garbled time" as_approver -n guarded annotate pvc data "${P}/delete-approved-at=today" "${dry}"
  refused "approval in a time with an offset" as_approver -n guarded annotate pvc data "${P}/delete-approved-at=2026-01-01T10:00:00+01:00" "${dry}"
  refused "approval in a month that does not exist" as_approver -n guarded annotate pvc data "${P}/delete-approved-at=2026-13-01T10:00:00Z" "${dry}"
  refused "approval on a kind the job does not know" as_approver -n guarded annotate configmap keep "${P}/delete-approved=$(uid -n guarded configmap keep)" "${dry}"
  refused "the UID of another object" k -n guarded delete pvc wrong-uid "${dry}"
  refused "an approval without a time" k -n guarded delete pvc no-time "${dry}"
  refused "an approval with a garbled time" k -n guarded delete pvc garbled "${dry}"
  refused "a resources-finalizer" merge -n guarded patch application app '{"metadata":{"finalizers":["resources-finalizer.argocd.argoproj.io"]}}'
  refused "a resources-finalizer with a suffix, by the approver" as_approver -n guarded patch application app --type=merge \
    -p '{"metadata":{"finalizers":["resources-finalizer.argocd.argoproj.io/background"]}}' "${dry}"
  refused "switch: scale to 0" k -n kyverno scale deployment admission --replicas=0 "${dry}"
  refused "switch: scale to 0, also with an approval" k -n kyverno scale deployment background --replicas=0 "${dry}"
  refused "switch: patch to 0" merge -n kyverno patch deployment admission '{"spec":{"replicas":0}}'
  refused "switch: delete" k -n kyverno delete deployment admission "${dry}"
  refused "switch: delete --all" k -n kyverno delete deployment --all "${dry}"
  refused "switch: approval set by another account" as_other -n kyverno annotate deployment admission "${P}/delete-approved=x" "${dry}"
  refused "switch: approval time set by another account" as_other -n kyverno annotate deployment admission "${P}/delete-approved-at=$(now)" "${dry}"
  refused "switch: approval in a garbled time" as_approver -n kyverno annotate deployment admission "${P}/delete-approved-at=today" "${dry}"
  refused "switch namespace: approval time set by another account" as_other annotate namespace switched "${P}/delete-approved-at=$(now)" "${dry}"
  refused "switch namespace: approval in a garbled time" as_approver annotate namespace switched "${P}/delete-approved-at=today" "${dry}"
  refused "switch namespace: label off" k label namespace switched "${S}-" "${dry}"
  refused "switch namespace: label value changed" k label namespace switched "${S}=false" --overwrite "${dry}"
  refused "switch namespace: approval set by another account" as_other annotate namespace switched "${P}/delete-approved=x" "${dry}"
  refused "job: through a subresource" merge --as="${JOB_USER}" -n guarded patch pvc ok --subresource=status \
    "{\"metadata\":{\"annotations\":{\"${P}/delete-approved\":null}}}"
  refused "job: another label" as_job -n guarded label pvc ok extra=1 "${dry}"
  refused "job: its spec" merge --as="${JOB_USER}" -n kyverno patch deployment background '{"spec":{"replicas":1}}'
  refused "job: an object that is not protected" as_job -n plain label configmap early x=1 "${dry}"
  refused "job: another annotation added" as_job -n guarded annotate pvc ok extra=1 "${dry}"
  refused "job: the approval changed" as_job -n guarded annotate pvc ok --overwrite "${P}/delete-approved-at=$(ago -60)" "${dry}"
  refused "job: another annotation removed" as_job -n guarded annotate pvc ok kubectl.kubernetes.io/last-applied-configuration- "${dry}"
  refused "job: a finalizer taken off" merge --as="${JOB_USER}" -n guarded patch pvc ok '{"metadata":{"finalizers":null}}'
  refused "job: an owner added" merge --as="${JOB_USER}" -n guarded patch pvc ok '{"metadata":{"ownerReferences":[{"apiVersion":"v1","kind":"ConfigMap","name":"keep","uid":"x"}]}}'
  refused "job: a deletion" as_job -n plain delete configmap early "${dry}"
  refused "job: a creation" as_job -n plain create configmap new "${dry}"
}
accepted() {
  allowed "approver approves" as_approver -n guarded annotate pvc data "${P}/delete-approved=$(uid -n guarded pvc data)" "${P}/delete-approved-at=$(now)" "${dry}"
  allowed "another account drops an approval" as_other -n guarded annotate pvc ok "${P}/delete-approved-" "${dry}"
  allowed "an approved claim is deleted" k -n guarded delete pvc ok "${dry}"
  allowed "a label beside the protected one" k label namespace guarded team=a "${dry}"
  allowed "another finalizer on an Application" merge -n guarded patch application app '{"metadata":{"finalizers":["example.test/x"]}}'
  allowed "switch: scale down to 1" k -n kyverno scale deployment admission --replicas=1 "${dry}"
  allowed "switch: approved patch to 0" merge -n kyverno patch deployment background '{"spec":{"replicas":0}}'
  allowed "switch: approved deletion" k -n kyverno delete deployment background "${dry}"
  allowed "switch namespace: approved label off" k label namespace switched-ok "${S}-" "${dry}"
  allowed "job: takes an approval away" as_job -n guarded annotate pvc ok "${P}/delete-approved-" "${P}/delete-approved-at-" "${dry}"
}
# The job's account is made cluster-admin for these, so that the policy alone limits it.
k create clusterrolebinding job-test --clusterrole=cluster-admin --user="${JOB_USER}" --dry-run=client -o yaml | k apply -f - >/dev/null
k -n plain create configmap early --dry-run=client -o yaml | k apply -f - >/dev/null
k -n plain annotate configmap early "${P}/delete-approved=x" --overwrite >/dev/null
refusals
accepted

# ---- each rule is needed: without it at least one of the checks above fails ----
policies >"${tmp}/policies.yaml"
quiet=1
for name in $(yq -N 'select(.kind == "ValidatingAdmissionPolicy") | .metadata.name' "${tmp}/policies.yaml"); do
  count="$(name="${name}" yq -N 'select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == strenv(name)) | .spec.validations | length' "${tmp}/policies.yaml")"
  for ((i = 0; i < count; i++)); do
    name="${name}" yq 'with(select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == strenv(name)); .spec.validations['"${i}"'].expression = "true")' \
      "${tmp}/policies.yaml" | k apply --server-side --force-conflicts -f - >/dev/null
    sleep 8
    before_failures="${failures}" before_passes="${passes}"
    seen="$( (refusals) 2>&1 | grep '^FAIL' | sed 's/^FAIL  //; s/: accepted.*//' | head -n 4 | paste -sd ';' || true)"
    failures="${before_failures}" passes="${before_passes}"
    rule="$(name="${name}" yq -N 'select(.kind == "ValidatingAdmissionPolicy" and .metadata.name == strenv(name)) | .spec.validations['"${i}"'].message' "${tmp}/policies.yaml")"
    if [[ -n "${seen}" ]]; then echo "needed: ${name}[${i}] (${rule#deletion-guard: }): ${seen}"; else bad "rule ${name}[${i}]" "no check turns red without it"; fi
    k apply --server-side --force-conflicts -f "${tmp}/policies.yaml" >/dev/null
  done
done
quiet=""
sleep 8
k delete clusterrolebinding job-test >/dev/null

# ---- the job ----
run_job() {
  k -n deletion-guard delete job sweep --ignore-not-found >/dev/null
  k -n deletion-guard create job sweep --from=cronjob/deletion-guard >/dev/null
  k -n deletion-guard wait --for=condition=Complete job/sweep --timeout=180s >/dev/null || bad "job" "did not complete"
  k -n deletion-guard logs job/sweep
}
# The claim ok keeps a fresh approval; data gets an old one, the CRD one from the future; no-time and garbled are there.
approve "$(ago 7200)" -n guarded pvc data
approve "$(ago -7200)" crd widgets.example.test
approve "$(ago 3000)" -n guarded application app
approve "$(ago 3700)" -n kyverno deployment background
approve "$(ago 3700)" namespace switched-ok
log="$(run_job)"
echo "${log}"
for gone in "-n guarded pvc data" "crd widgets.example.test" "-n guarded pvc no-time" "-n guarded pvc garbled" \
  "-n kyverno deployment background" "namespace switched-ok"; do
  # shellcheck disable=SC2086
  left="$(annotation delete-approved ${gone})$(annotation delete-approved-at ${gone})"
  if [[ -z "${left}" ]]; then ok "job: ended ${gone}"; else bad "job: ended ${gone}" "${left}"; fi
done
for kept in "-n guarded pvc ok" "-n guarded application app"; do
  # shellcheck disable=SC2086
  if [[ -n "$(annotation delete-approved ${kept})" ]]; then ok "job: kept ${kept}"; else bad "job: kept ${kept}" gone; fi
done
if [[ "${log}" == *"deletion-guard: run ok"* && "${log}" == *"took back the approval of persistentvolumeclaims guarded/data"* ]]; then ok "job: its log lines"; else bad "job: its log lines" "${log}"; fi
refused "after the job, the old approval is none" k -n guarded delete pvc data "${dry}"
refused "after the job, the garbled one is none" k -n guarded delete pvc garbled "${dry}"
allowed "an approved deletion within the hour" k -n guarded delete pvc ok --wait=false

# ---- what still works ----
cat >"${tmp}/work.yaml" <<YAML
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: db, namespace: guarded, labels: {${L}: "true"}}
spec:
  serviceName: db
  replicas: 2
  selector: {matchLabels: {app: db}}
  volumeClaimTemplates:
    - metadata: {name: v, labels: {${L}: "true"}}
      spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Mi}}}
  template:
    metadata: {labels: {app: db}}
    spec:
      terminationGracePeriodSeconds: 0
      containers: [{name: c, image: registry.k8s.io/pause:3.10, volumeMounts: [{name: v, mountPath: /v}]}]
---
apiVersion: batch/v1
kind: CronJob
metadata: {name: tick, namespace: plain}
spec:
  schedule: "* * * * *"
  successfulJobsHistoryLimit: 1
  jobTemplate:
    spec:
      template:
        spec:
          restartPolicy: Never
          containers: [{name: c, image: "curlimages/curl:8.17.0", command: ["true"]}]
YAML
k apply -f "${tmp}/work.yaml" >/dev/null
allowed "a protected StatefulSet starts" k -n guarded rollout status statefulset/db --timeout=180s
allowed "a protected StatefulSet rolls" k -n guarded rollout restart statefulset/db
allowed "its rollout ends" k -n guarded rollout status statefulset/db --timeout=180s
allowed "a StatefulSet's Pod is deleted" k -n guarded delete pod db-0 --wait=true
allowed "and replaced" k -n guarded rollout status statefulset/db --timeout=180s
allowed "a protected StatefulSet scales down to 1" k -n guarded scale statefulset/db --replicas=1
allowed "a switch rolls" k -n kyverno rollout restart deployment/admission
allowed "its rollout ends" k -n kyverno rollout status deployment/admission --timeout=180s
node="$(k -n kyverno get pods -l app=admission -o jsonpath='{.items[0].spec.nodeName}')"
allowed "a drain" k drain "${node}" --ignore-daemonsets --delete-emptydir-data --force --timeout=180s
allowed "uncordon" k uncordon "${node}"
allowed "the switch is up after the drain" k -n kyverno rollout status deployment/admission --timeout=180s
allowed "a switch scales down to 1" k -n kyverno scale deployment admission --replicas=1

mkdir -p "${tmp}/thing/templates"
printf 'apiVersion: v2\nname: thing\nversion: 0.1.0\n' >"${tmp}/thing/Chart.yaml"
printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata: {name: thing}\nspec:\n  replicas: {{ .Values.n }}\n  selector: {matchLabels: {a: thing}}\n  template:\n    metadata: {labels: {a: thing}}\n    spec: {containers: [{name: c, image: registry.k8s.io/pause:3.10}]}\n' \
  >"${tmp}/thing/templates/deployment.yaml"
allowed "a Helm install of unlabelled things" h install thing "${tmp}/thing" -n plain --set n=1 --wait
allowed "a Helm upgrade" h upgrade thing "${tmp}/thing" -n plain --set n=2 --wait
allowed "a Helm uninstall" h uninstall thing -n plain --wait
k -n plain create deployment owner --image=registry.k8s.io/pause:3.10 >/dev/null 2>&1 || true
k -n plain rollout status deployment/owner --timeout=180s >/dev/null
allowed "an owner is deleted" k -n plain delete deployment owner
allowed "and its ReplicaSets and Pods are collected" k -n plain wait --for=delete replicaset,pod -l app=owner --timeout=120s

# A CronJob's own clean-up: its first Job goes when the second has succeeded.
first=""
for _ in $(seq 90); do
  first="$(k -n plain get jobs -o name | grep /tick- | head -n 1 || true)"
  [[ -z "${first}" ]] || break
  sleep 2
done
allowed "a CronJob removes its old Job" k -n plain wait --for=delete "${first:-job/none-ran}" --timeout=200s

# A namespace's approved end: refused first, then stuck on what is protected in it, then gone.
k create namespace ending >/dev/null
printf 'apiVersion: v1\nkind: PersistentVolumeClaim\nmetadata: {name: data, namespace: ending, labels: {%s: "true"}}\nspec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Mi}}}\n' "${L}" | k apply -f - >/dev/null
k label namespace ending "${L}=true" >/dev/null
refused "a protected namespace" k delete namespace ending
approve "$(now)" namespace ending
allowed "the approved namespace is deleted" k delete namespace ending --wait=false
sleep 20
conditions="$(k get namespace ending -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}: {.message}{"\n"}{end}')"
echo "${conditions}"
if [[ "${conditions}" == *deletion-guard* ]]; then ok "what blocks a Terminating namespace is in its conditions"; else bad "conditions" "${conditions}"; fi
allowed "find it" k -n ending get persistentvolumeclaims -l "${L}"
approve "$(now)" -n ending pvc data
allowed "the claim is deleted" k -n ending delete pvc data --ignore-not-found
allowed "the namespace ends" k wait --for=delete namespace/ending --timeout=200s

echo "deletion-guard-kind: ${passes} checks passed, ${failures} failed"
((failures == 0))
