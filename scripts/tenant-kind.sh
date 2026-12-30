#!/usr/bin/env bash
# The Argo CD objects of the chart tenant on a throwaway kind cluster, tenant-proof: Argo CD 3.6.7, a Git server in the
# cluster and throwaway signing keys. It shows that each project takes only its own keys, what the two projects refuse,
# and that both Applications get Synced with a stand-in app that uses each kind the app's project allows. Not run by CI.
# Needs docker, kind, kubectl, helm, yq (mikefarah), jq, gpg, git and perl, and the network (chart and images).
# Takes about 10 minutes.
#
# Env: HELM (default helm); ARGOCD_CHART (the pinned chart's archive, else it is fetched). KEEP=1 keeps the cluster.
# The script deletes only a cluster that it made. Its HOME, key ring and kubeconfig are temporary.
# The expressions in single quotes are data for kubectl, yq and jq.
# shellcheck disable=SC2016
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
HELM="$(command -v "${HELM:-helm}")"
CLUSTER=tenant-proof
NODE_IMAGE='kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0'
ARGOCD_CHART_VERSION=10.20.13
ARGOCD_TAG='v3.6.7@sha256:a7a33ec4006a976e962585ba7333777e5c065ba92e7860b4d5f8a91f6e826910'
CHART_SHA=189bfb67c3868610b188177e3d0d3849ffcf0241c390aef504a2609f4f3e9c9c

tmp="$(mktemp -d)"
export HOME="${tmp}/home" GNUPGHOME="${tmp}/gnupg" KUBECONFIG="${tmp}/kubeconfig"
export HELM_CACHE_HOME="${tmp}/helm/cache" HELM_CONFIG_HOME="${tmp}/helm/config" HELM_DATA_HOME="${tmp}/helm/data"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=rig GIT_AUTHOR_EMAIL=rig@rig.invalid GIT_COMMITTER_NAME=rig GIT_COMMITTER_EMAIL=rig@rig.invalid
mkdir -p "${HOME}" "${tmp}/src"
mkdir -m 700 "${GNUPGHOME}"

made=""
passes=0
failures=0
cleanup() {
  gpgconf --kill all 2>/dev/null || true
  if [[ "${KEEP:-}" == 1 ]]; then
    echo "kept: the cluster ${CLUSTER} and ${tmp}"
  else
    [[ -z "${made}" ]] || kind delete cluster --name "${CLUSTER}" --kubeconfig "${KUBECONFIG}"
    rm -rf -- "${tmp}"
  fi
}
trap cleanup EXIT
trap 'exit 1' INT TERM

k() { kubectl --context "kind-${CLUSTER}" "$@"; }
h() { "${HELM}" --kube-context "kind-${CLUSTER}" "$@"; }
ok() {
  passes=$((passes + 1))
  echo "ok    $1"
}
bad() {
  failures=$((failures + 1))
  echo "FAIL  $1: ${2//$'\n'/ }" | cut -c1-600
}

# --- the cluster, the keys, the Git server and Argo CD ------------------------------------------------------------------
clusters="$(kind get clusters)"
! grep -qx "${CLUSTER}" <<<"${clusters}" || {
  echo "tenant-kind: the cluster ${CLUSTER} exists already; nothing was touched" >&2
  exit 2
}
made=1
kind create cluster --name "${CLUSTER}" --kubeconfig "${KUBECONFIG}" --image "${NODE_IMAGE}" --wait 120s || {
  made=""
  exit 1
}

declare -A KEY=()
for name in platform app; do
  gpg --batch --quiet --passphrase '' --quick-gen-key "${name} <${name}@rig.invalid>" ed25519 sign 30d >/dev/null 2>&1
  KEY[${name}]="$(gpg --with-colons --list-keys "${name}@rig.invalid" 2>/dev/null | awk -F: '$1 == "pub" {print $5; exit}')"
done

# git-http-backend behind a few lines of perl, in the image of Argo CD itself; pushes go through kubectl exec.
cat >"${tmp}/server.pl" <<'PERL'
use strict; use IO::Socket::INET;
$SIG{CHLD} = "IGNORE";
my $s = IO::Socket::INET->new(LocalPort => 8080, Listen => 50, ReuseAddr => 1) or die "$!";
while (1) {
  my $c = $s->accept or next;
  if (fork) { close $c; next }
  $SIG{CHLD} = "DEFAULT";
  my $line = <$c> // exit;
  my ($method, $path) = split / /, $line;
  my %h;
  while (my $l = <$c>) { last if $l =~ /^\r?\n$/; $h{lc $1} = $2 if $l =~ /^([^:]+):\s*(.*?)\r?\n/ }
  my $body = "";
  read($c, $body, $h{"content-length"}) if $h{"content-length"};
  my ($p, $q) = split /\?/, $path, 2;
  local %ENV = (%ENV, GIT_PROJECT_ROOT => "/repos", GIT_HTTP_EXPORT_ALL => 1, PATH_INFO => $p, QUERY_STRING => $q // "",
    REQUEST_METHOD => $method, CONTENT_TYPE => $h{"content-type"} // "", CONTENT_LENGTH => length $body,
    HTTP_CONTENT_ENCODING => $h{"content-encoding"} // "", GIT_PROTOCOL => $h{"git-protocol"} // "");
  open(my $f, ">", "/tmp/in.$$") or die; binmode $f; print $f $body; close $f;
  my $out = `/usr/lib/git-core/git-http-backend </tmp/in.$$`;
  unlink "/tmp/in.$$";
  my ($head, $rest) = split /\r\n\r\n/, $out, 2;
  my $status = $head =~ s/^Status: (.*?)\r\n//m ? $1 : "200 OK";
  print $c "HTTP/1.1 $status\r\nConnection: close\r\nContent-Length: ", length($rest // ""), "\r\n$head\r\n\r\n", $rest // "";
  exit;
}
PERL
k create namespace git >/dev/null
k -n git create configmap server --from-file="${tmp}/server.pl" >/dev/null
k -n git apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: {name: git}
spec:
  selector: {matchLabels: {app: git}}
  template:
    metadata: {labels: {app: git}}
    spec:
      containers:
        - name: git
          image: quay.io/argoproj/argocd:${ARGOCD_TAG}
          command: [perl, /srv/server.pl]
          readinessProbe: {tcpSocket: {port: 8080}, periodSeconds: 2}
          volumeMounts: [{name: srv, mountPath: /srv}, {name: repos, mountPath: /repos}]
      volumes: [{name: srv, configMap: {name: server}}, {name: repos, emptyDir: {}}]
---
apiVersion: v1
kind: Service
metadata: {name: git}
spec:
  selector: {app: git}
  ports: [{port: 80, targetPort: 8080}]
YAML
k -n git rollout status deploy/git --timeout=300s >/dev/null
printf '#!/bin/sh\nexec %q --kubeconfig %q --context kind-%s -n git exec -i deploy/git -c git -- "$1" "$2"\n' \
  "$(command -v kubectl)" "${KUBECONFIG}" "${CLUSTER}" >"${tmp}/gitexec"
chmod +x "${tmp}/gitexec"

chart="${ARGOCD_CHART:-}"
if [[ -z "${chart}" ]]; then
  "${HELM}" pull argo-cd --repo https://argoproj.github.io/argo-helm --version "${ARGOCD_CHART_VERSION}" -d "${tmp}" >/dev/null
  chart="${tmp}/argo-cd-${ARGOCD_CHART_VERSION}.tgz"
fi
echo "${CHART_SHA}  ${chart}" | sha256sum -c --quiet -
{
  printf 'global: {image: {tag: "%s"}}\n' "${ARGOCD_TAG}"
  printf 'dex: {enabled: false}\nnotifications: {enabled: false}\napplicationSet: {replicas: 0}\n'
  printf 'repoServer: {extraArgs: [--revision-cache-expiration=1s]}\n'
  printf 'configs:\n  cm: {timeout.reconciliation: 5s, timeout.reconciliation.jitter: 0s}\n  gpg:\n    keys:\n'
  for name in platform app; do
    printf '      "%s": |\n' "${KEY[${name}]}"
    gpg --armor --export "${KEY[${name}]}" 2>/dev/null | sed 's/^/        /'
  done
} >"${tmp}/argocd.yaml"
h install argocd "${chart}" -n argocd --create-namespace -f "${tmp}/argocd.yaml" --wait --timeout 8m >/dev/null

# Stand-ins for the CRDs of the kinds that the app may hold: any object of the kind is accepted.
while read -r group version kind plural; do
  cat <<YAML
---
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: ${plural}.${group}
  annotations: {api-approved.kubernetes.io: "unapproved, a stand-in of a test"}
spec:
  group: ${group}
  scope: Namespaced
  names: {kind: ${kind}, plural: ${plural}}
  versions:
    - {name: ${version}, served: true, storage: true, schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}}
YAML
done <<'CRDS' | k apply -f - >/dev/null
external-secrets.io v1 ExternalSecret externalsecrets
external-secrets.io v1 SecretStore secretstores
gateway.networking.k8s.io v1 HTTPRoute httproutes
monitoring.coreos.com v1 PrometheusRule prometheusrules
monitoring.coreos.com v1 ServiceMonitor servicemonitors
monitoring.googleapis.com v1 PodMonitoring podmonitorings
monitoring.googleapis.com v1 Rules rules
networking.gke.io v1 GCPBackendPolicy gcpbackendpolicies
networking.gke.io v1 HealthCheckPolicy healthcheckpolicies
CRDS
k wait --for=condition=Established crd --all --timeout=60s >/dev/null

# --- the repositories ---------------------------------------------------------------------------------------------------
g() {
  local repo=$1
  shift
  git -C "${tmp}/src/${repo}" "$@"
}
# publish REPO BRANCH KEY MESSAGE: everything of the clone, signed by that key, pushed.
publish() {
  g "$1" add -A
  g "$1" commit -q --allow-empty "-S${KEY[$3]}" -m "$4"
  g "$1" -c protocol.ext.allow=always push -q "ext::${tmp}/gitexec %S /repos/$1.git" "$2"
}
repo() {
  k -n git exec deploy/git -c git -- git init -q --bare -b "$2" "/repos/$1.git"
  git init -q -b "$2" "${tmp}/src/$1"
}
repo deploy platform
repo app main

# The tenant: release shop, environment dev. The certificate is a placeholder; nothing reads it here.
cat >"${tmp}/tenant.yaml" <<YAML
release: shop
protected: true
dbQuota: {hard: {pods: "5"}}
dbLimitRange:
  container:
    default: {memory: 256Mi}
    defaultRequest: {cpu: 50m, memory: 64Mi}
    max: {memory: 1Gi}
    min: {cpu: 10m, memory: 32Mi}
openbaoCA: |
  -----BEGIN CERTIFICATE-----
  dGVzdA==
  -----END CERTIFICATE-----
argocd:
  enabled: true
  platform: {repoURL: "http://git.git.svc/deploy.git", keys: ["${KEY[platform]}"]}
  app: {repoURL: "http://git.git.svc/app.git", path: chart, valueFiles: [values.dev.yaml], keys: ["${KEY[app]}"]}
YAML
"${HELM}" template tenant ./tenant -f "${tmp}/tenant.yaml" >"${tmp}/render.yaml"
mkdir -p "${tmp}/src/deploy/clusters/apps/tenants/shop-dev/manifests"
yq 'select(.apiVersion != "argoproj.io/v1alpha1")' "${tmp}/render.yaml" >"${tmp}/src/deploy/clusters/apps/tenants/shop-dev/manifests/tenant.yaml"
# The two kinds of the base that the chart secret-store renders for a namespace.
cat >"${tmp}/src/deploy/clusters/apps/tenants/shop-dev/manifests/store.yaml" <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata: {name: external-secrets, namespace: shop-dev}
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata: {name: openbao, namespace: shop-dev}
spec: {}
YAML

# The stand-in app: one object of each kind of the app's project, in the namespace where app-lib puts it. Nothing
# starts a Pod.
mkdir -p "${tmp}/src/app/chart/templates"
printf 'apiVersion: v2\nname: app\nversion: 0.1.0\n' >"${tmp}/src/app/chart/Chart.yaml"
printf 'greeting: hello\n' >"${tmp}/src/app/chart/values.dev.yaml"
cat >"${tmp}/src/app/chart/templates/app.yaml" <<'YAML'
{{- define "pod" }}
    metadata: {labels: {app: stand-in}}
    spec:
      restartPolicy: {{ . }}
      containers: [{name: c, image: registry.invalid/none:1}]
{{- end }}
{{- $db := printf "%s-db" .Release.Namespace }}
apiVersion: v1
kind: ConfigMap
metadata: {name: app, namespace: {{ .Release.Namespace }}}
data: {greeting: {{ .Values.greeting | quote }}}
---
apiVersion: v1
kind: Secret
metadata: {name: db-names, namespace: {{ $db }}}
stringData: {username: app}
---
apiVersion: v1
kind: Service
metadata: {name: app, namespace: {{ .Release.Namespace }}}
spec: {selector: {app: stand-in}, ports: [{port: 80}]}
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: app, namespace: {{ .Release.Namespace }}}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: backups, namespace: {{ $db }}}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Mi}}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: app, namespace: {{ .Release.Namespace }}}
spec:
  replicas: 0
  selector: {matchLabels: {app: stand-in}}
  template:
{{- include "pod" "Always" }}
---
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: db, namespace: {{ $db }}}
spec:
  replicas: 0
  serviceName: db
  selector: {matchLabels: {app: stand-in}}
  template:
{{- include "pod" "Always" }}
---
apiVersion: batch/v1
kind: Job
metadata: {name: migrate, namespace: {{ .Release.Namespace }}}
spec:
  suspend: true
  template:
{{- include "pod" "Never" }}
---
apiVersion: batch/v1
kind: CronJob
metadata: {name: backup, namespace: {{ $db }}}
spec:
  schedule: "0 3 * * *"
  suspend: true
  jobTemplate:
    spec:
      template:
{{- include "pod" "Never" | indent 4 }}
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata: {name: app, namespace: {{ .Release.Namespace }}}
spec: {scaleTargetRef: {apiVersion: apps/v1, kind: Deployment, name: app}, maxReplicas: 2}
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata: {name: app, namespace: {{ .Release.Namespace }}}
spec: {minAvailable: 0, selector: {matchLabels: {app: stand-in}}}
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: app, namespace: {{ .Release.Namespace }}}
spec: {defaultBackend: {service: {name: app, port: {number: 80}}}}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: app-allow, namespace: {{ .Release.Namespace }}}
spec: {podSelector: {matchLabels: {app: stand-in}}, ingress: [{ports: [{port: 80}]}]}
{{- range $kind, $api := dict "ExternalSecret" "external-secrets.io" "HTTPRoute" "gateway.networking.k8s.io" "PrometheusRule" "monitoring.coreos.com" "ServiceMonitor" "monitoring.coreos.com" "PodMonitoring" "monitoring.googleapis.com" "Rules" "monitoring.googleapis.com" "GCPBackendPolicy" "networking.gke.io" "HealthCheckPolicy" "networking.gke.io" }}
---
apiVersion: {{ $api }}/v1
kind: {{ $kind }}
metadata: {name: app, namespace: {{ $.Release.Namespace }}}
spec: {}
{{- end }}
YAML
publish deploy platform platform base
publish app main app app

# The projects and Applications, as the platform's root would write them.
yq 'select(.apiVersion == "argoproj.io/v1alpha1")' "${tmp}/render.yaml" | k apply -f - >/dev/null

# --- what Argo CD says --------------------------------------------------------------------------------------------------
app_json() { k -n argocd get application "$1" -o json; }
# said APP: its conditions and the message of its last sync, with what it said of each object.
said() {
  app_json "$1" | jq -r '[.status.conditions[]?.message, .status.operationState.message,
    .status.operationState.syncResult.resources[]?.message] | map(select(. != null)) | join("; ")'
}
synced_head() {
  app_json "$1" | jq -e --arg rev "$(g "$2" rev-parse HEAD)" '.status.sync.revision == $rev and .status.sync.status == "Synced"
    and ((.status.conditions // []) | length) == 0'
}
# wait_synced APP REPO: Synced at the head of REPO, with no condition.
wait_synced() {
  local end=$((SECONDS + 240))
  until synced_head "$1" "$2" >/dev/null 2>&1; do
    ((SECONDS < end)) || return 1
    sleep 3
  done
}
synced() {
  if wait_synced "$1" "$2"; then ok "$3"; else bad "$3" "$(app_json "$1" | jq -c '.status | {sync, conditions, operationState: .operationState.message}')"; fi
}
# refused NAME APP REPO BRANCH KEY FILE REASON [KIND NAMESPACE OBJECT]: publishes FILE (empty: an empty commit) signed
# by KEY. Argo CD must give REASON, and the object must not be there. The commit is then taken back.
refused() {
  local name=$1 app=$2 repo=$3 branch=$4 key=$5 file=$6 reason=$7 end out="" rev good=app
  shift 7
  [[ -z "${file}" ]] || cp "${tmp}/extra.yaml" "${tmp}/src/${repo}/${file}"
  publish "${repo}" "${branch}" "${key}" "${name}"
  rev="$(g "${repo}" rev-parse HEAD)"
  end=$((SECONDS + 120))
  while ((SECONDS < end)); do
    out="$(said "${app}")"
    # a refusal of a project is the message of a sync: it counts only from the sync of this commit
    [[ "${reason}" != *'not permitted'* ]] || app_json "${app}" | jq -e --arg rev "${rev}" \
      '(.status.operationState | .syncResult.revision // .operation.sync.revision) == $rev' >/dev/null || out=""
    ! grep -qE -- "${reason}" <<<"${out}" || break
    sleep 3
  done
  if ! grep -qE -- "${reason}" <<<"${out}"; then
    bad "${name}" "no \"${reason}\": ${out}"
  elif (($#)) && [[ -n "$(k get "$1" "$3" ${2:+-n "$2"} --ignore-not-found -o name)" ]]; then
    bad "${name}" "$1 $3 is there"
  elif app_json "${app}" | jq -e --arg rev "${rev}" '.status.operationState
    | .syncResult.revision == $rev and .phase == "Succeeded"' >/dev/null; then
    bad "${name}" "the commit was synced"
  else
    ok "${name}: $(grep -oE -- ".{0,60}(${reason}).{0,40}" <<<"${out}" | head -n 1)"
  fi
  [[ -z "${file}" ]] || rm "${tmp}/src/${repo}/${file}"
  [[ "${repo}" == app ]] || good=platform
  publish "${repo}" "${branch}" "${good}" "take back: ${name}"
  wait_synced "${app}" "${repo}" || bad "${name}: taken back" "$(said "${app}")"
}

# --- c: both get Synced -------------------------------------------------------------------------------------------------
synced shop-dev-base deploy "c: the base Application is Synced"
synced shop-dev app "c: the app Application is Synced"
allowed="$(yq 'select(.kind == "AppProject" and .metadata.name == "shop-dev") | .spec.namespaceResourceWhitelist[] | .kind' "${tmp}/render.yaml" | LC_ALL=C sort)"
held="$(app_json shop-dev | jq -r '.status.resources[].kind' | LC_ALL=C sort -u)"
if [[ "${allowed}" == "${held}" ]]; then
  ok "c: the app holds each kind its project allows ($(wc -l <<<"${held}"))"
else
  bad "c: each allowed kind" "allowed: ${allowed}; held: ${held}"
fi
for name in shop-dev shop-dev-db; do
  if [[ "$(k -n "${name}" get configmap openbao-ca -o jsonpath='{.data.ca\.crt}')" == *CERTIFICATE* ]]; then
    ok "c: openbao-ca in ${name}"
  else
    bad "c: openbao-ca in ${name}" "missing"
  fi
done
# From here on without retries: a refused sync would hold the next commit back for minutes, and its message would
# stand for the next check. Without `retry` Argo CD retries an automated sync all the same, so the limit is 0.
for name in shop-dev shop-dev-base; do
  k -n argocd patch application "${name}" --type json -p '[{"op": "replace", "path": "/spec/syncPolicy/retry", "value": {"limit": 0}}]' >/dev/null
done

# --- a: the keys ----------------------------------------------------------------------------------------------------------
refused "a: the platform's key in the app's project" shop-dev app main platform "" 'signed with unallowed key'
refused "a: the app's key in the base project" shop-dev-base deploy platform app "" 'signed with unallowed key'

# --- b: what the app's project refuses ------------------------------------------------------------------------------------
denied='is not permitted in project'
# no NAME KIND NAMESPACE OBJECT WHAT, the manifest on stdin. WHAT is what Argo CD must name as not permitted.
no() {
  cat >"${tmp}/extra.yaml"
  refused "b: $1" shop-dev app main app chart/templates/extra.yaml "$5 ${denied}" "$2" "$3" "$4"
}
no "a Namespace" namespace "" other 'resource :Namespace' <<'YAML'
apiVersion: v1
kind: Namespace
metadata: {name: other}
YAML
no "a ResourceQuota" resourcequota shop-dev wide 'resource :ResourceQuota' <<'YAML'
apiVersion: v1
kind: ResourceQuota
metadata: {name: wide, namespace: shop-dev}
spec: {hard: {pods: "999"}}
YAML
no "a LimitRange" limitrange shop-dev wide 'resource :LimitRange' <<'YAML'
apiVersion: v1
kind: LimitRange
metadata: {name: wide, namespace: shop-dev}
spec: {limits: [{type: Container, max: {cpu: "99"}}]}
YAML
no "a NetworkPolicy in another namespace" networkpolicy default open 'namespace default' <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: open, namespace: default}
spec: {podSelector: {}, ingress: [{}]}
YAML
no "a Role" role shop-dev wide 'resource rbac.authorization.k8s.io:Role' <<'YAML'
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: wide, namespace: shop-dev}
rules: [{apiGroups: ["*"], resources: ["*"], verbs: ["*"]}]
YAML
no "a RoleBinding" rolebinding shop-dev wide 'resource rbac.authorization.k8s.io:RoleBinding' <<'YAML'
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: wide, namespace: shop-dev}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: admin}
subjects: [{kind: ServiceAccount, name: app, namespace: shop-dev}]
YAML
no "a ClusterRole" clusterrole "" wide 'resource rbac.authorization.k8s.io:ClusterRole' <<'YAML'
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: wide}
rules: [{apiGroups: ["*"], resources: ["*"], verbs: ["*"]}]
YAML
no "an object in another namespace" configmap default elsewhere 'namespace default' <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata: {name: elsewhere, namespace: default}
YAML

# --- d: beyond the brief --------------------------------------------------------------------------------------------------
# The base keeps openbao-ca: the app's project allows ConfigMaps, and two Applications never own one object.
cat >"${tmp}/extra.yaml" <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata: {name: openbao-ca, namespace: shop-dev}
data: {ca.crt: of the app}
YAML
refused "d: the app takes openbao-ca" shop-dev app main app chart/templates/extra.yaml 'ConfigMap/openbao-ca is part of'
if [[ "$(k -n shop-dev get configmap openbao-ca -o jsonpath='{.data.ca\.crt}')" == *CERTIFICATE* ]]; then
  ok "d: openbao-ca is unchanged"
else
  bad "d: openbao-ca" "changed"
fi
# The app writes NetworkPolicies, but not the base's default-deny.
cat >"${tmp}/extra.yaml" <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny, namespace: shop-dev}
spec: {podSelector: {}, policyTypes: [Ingress, Egress], ingress: [{}], egress: [{}]}
YAML
refused "d: the app takes default-deny" shop-dev app main app chart/templates/extra.yaml 'NetworkPolicy/default-deny is part of'
if [[ "$(k -n shop-dev get networkpolicy default-deny -o json | jq -c '[.spec.ingress, .spec.egress]')" == '[null,null]' ]]; then
  ok "d: default-deny is unchanged"
else
  bad "d: default-deny" "changed"
fi
# The base project may write its own two Namespaces and no other.
cat >"${tmp}/extra.yaml" <<'YAML'
apiVersion: v1
kind: Namespace
metadata: {name: other}
YAML
refused "d: another Namespace in the base" shop-dev-base deploy platform platform clusters/apps/tenants/shop-dev/manifests/extra.yaml "resource :Namespace ${denied}" namespace "" other

# The other order: the app has the name first. The base then takes the object, and its sync is not stopped.
app_refused() { grep -qE '[Ss]hared ?[Rr]esource|is part of' <<<"$(said shop-dev)"; }
claimed() {
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: claimed, namespace: shop-dev}\ndata: {of: %s}\n' "$1"
}
owner() { [[ "$(k -n shop-dev get configmap claimed -o jsonpath='{.data.of}' 2>/dev/null)" == "$1" ]]; }
within() {
  local end=$((SECONDS + $1))
  shift
  until "$@"; do
    ((SECONDS < end)) || return 1
    sleep 3
  done
}
claimed app >"${tmp}/src/app/chart/templates/claimed.yaml"
publish app main app "the app claims a name"
if within 180 owner app; then
  claimed platform >"${tmp}/src/deploy/clusters/apps/tenants/shop-dev/manifests/claimed.yaml"
  printf '{apiVersion: v1, kind: ResourceQuota, metadata: {name: later, namespace: shop-dev}, spec: {hard: {pods: "3"}}}\n' >"${tmp}/src/deploy/clusters/apps/tenants/shop-dev/manifests/later.yaml"
  publish deploy platform platform "the base adds an object of that name, and a quota"
  if within 180 owner platform && within 30 k -n shop-dev get resourcequota later -o name >/dev/null; then
    ok "d: the base takes a name that the app had first, and its other changes come too"
  else
    bad "d: the base takes a name that the app had first" "$(said shop-dev-base)"
  fi
  publish app main app "the app tries again"
  if within 120 app_refused; then ok "d: the app does not get it back"; else bad "d: the app does not get it back" "$(said shop-dev)"; fi
  sleep 20
  if owner platform; then ok "d: the object stays the base's"; else bad "d: the object stays the base's" "changed"; fi
else
  bad "d: the app claims a name" "$(said shop-dev)"
fi

echo "tenant-kind: ${passes} passed, ${failures} failed"
((failures == 0))
