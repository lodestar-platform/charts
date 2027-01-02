# tenant

What a cluster admin sets up once for a project in an environment, before the project deploys. It is the admin
bootstrap of [`fullstack_template`](https://github.com/lodestar-platform/fullstack_template) (`infra/k8s/bootstrap`
at `v7.0.0`), moved here with one difference: its Namespaces are kept (below). What Argo CD needs for a tenant (the
[projects and Applications](#argo-cd-projects-and-applications), the [protected label](#the-protected-label) and
[`openbao-ca`](#openbaos-ca)) is the chart's own, and off unless you set it.

Each release is a signed package, `oci://ghcr.io/lodestar-platform/charts/tenant` ([Release a chart](../docs/releases.md)).
From version 1.0.0 on, these rules say what a new version may change: [Compatibility](../docs/compatibility.md).

## What it renders

| Objects | In | Renders when |
|---|---|---|
| Namespace, on the restricted Pod Security profile | the app's and the database's | always; the database's with `database.inCluster` |
| Role and RoleBinding `bootstrap-deployer`: what a deploy of the app needs, and no RBAC | each namespace | the same |
| Role and RoleBinding `bootstrap-drift`: `get` and `list` only, never Secrets | each namespace | `drift.name` is set |
| NetworkPolicy `default-deny` | each namespace | `defaultDeny` |
| ResourceQuota and LimitRange | the app's | always |
| ResourceQuota and LimitRange | the database's | `dbQuota`, `dbLimitRange` |
| ConfigMap `openbao-ca` | each namespace | `openbaoCA` is set |
| two AppProjects and two Applications | `argocd` | `argocd.enabled` |

The app namespace is `namespace`, else `<release>-<environment>`; the database's adds `-<dbSuffix>`.

The script of the template also prints the app's own Role and RoleBinding, its ServiceAccount and its
`ClusterRules`. Those are objects of the app, not of this chart: [`app-lib`](../app-lib/README.md) renders them.
Its Role and RoleBinding are off there by default (`rbac.create: false`), because the deployer may not create RBAC. Without
the template's script, an admin renders them once with `rbac.create: true` and applies them.

## Use

Render it and apply it as a cluster admin:

```bash
helm template tenant oci://ghcr.io/lodestar-platform/charts/tenant --version 1.1.1 \
  -f values.dev.yaml --set release=my-service >tenant.yaml
kubectl apply -f tenant.yaml
```

In a checkout of this repository, `./tenant` in place of the address and the version renders your working copy.

- Set `release`. Without it the namespaces are `-<environment>`, which the cluster refuses.
- Set `deployer.name`. The default, `your-deployer`, is a placeholder that nothing refuses: it binds no real identity.
- Without `argocd.enabled` the chart does not check the form of `release` and `namespace` (the template's script does).

## The namespaces are kept

Both Namespaces carry `helm.sh/resource-policy: keep` and `argocd.argoproj.io/sync-options: Prune=false,Delete=false`,
so that neither Helm nor Argo CD deletes them, and with them the database's data.

- `helm uninstall` keeps the namespaces and what else is in them. It removes the rest of this chart: the Roles and
  RoleBindings, the `default-deny` NetworkPolicies, the ResourceQuotas and the LimitRanges. The namespaces are then
  without those limits.
- An upgrade that no longer renders a namespace (`database.inCluster: false`) keeps it too.
- Installing it again under the same release name takes the kept namespaces over, with Helm 3 and Helm 4. Another
  release name is refused (`invalid ownership metadata`).
- Namespaces that `kubectl apply` made before are refused the same way. Install once with `--take-ownership` to take
  them and the other objects over; what is in them stays (tested with Helm 4).
- To delete a namespace, use `kubectl delete namespace`.

[`values.yaml`](values.yaml) says what each value does. [`values.schema.json`](values.schema.json) refuses an unknown
key. Examples for the environments are in [`ci/`](ci). `fullname`, `nameOverride`, `serviceAccountName`,
`sharedServiceAccount`, `gmpClusterRules` and `quotaReleases` change nothing that this chart renders: the template's
script and tests read them.

The comments in the templates and values name files of the template.

## Argo CD: projects and Applications

With `argocd.enabled` the chart renders two projects and two Applications in the namespace `argocd` (Argo CD 3.6). A
project has one list of signing keys, so a tenant has two:

| Project and Application | Reads | Signed by | May write |
|---|---|---|---|
| `<release>-<environment>-base` | `argocd.platform.repoURL`, branch `platform`, folder `clusters/apps/tenants/<release>-<environment>/manifests` | `argocd.platform.keys` | its own Namespaces (by name), ResourceQuota, LimitRange, NetworkPolicy, Role, RoleBinding, ConfigMap, ServiceAccount, SecretStore |
| `<release>-<environment>` | `argocd.app.repoURL`, `revision`, the Helm chart in `path` | `argocd.app.keys` | the kinds below |

**Name a branch in full, `refs/heads/NAME`, also in `argocd.app.revision`.** Argo CD compares short names, so a tag with the name of the
branch could be taken for it, on an older commit whose signature is still good.

```yaml
release: shop
environment: dev
protected: true
openbaoCA: |
  -----BEGIN CERTIFICATE-----
  ...
argocd:
  enabled: true
  platform:
    repoURL: https://github.com/<org>/<platform-repo>.git
    keys: ["<16 hex digits>"]
  app:
    repoURL: https://github.com/<org>/<app-repo>.git
    path: charts/app
    valueFiles: [values.dev.yaml]
    keys: ["<16 hex digits>"]
```

- The base objects are this chart's own output without the four Argo CD objects. Put them into the folder that the base
  Application reads; put the four Argo CD objects where the platform's root Application reads them.
- The keys' public halves must be in Argo CD's key ring.
- Both projects reach both namespaces (`-db` only with `database.inCluster`): the app is one release that writes into
  both, and a project has one list of kinds for all its destinations.
- `namespace` must stay empty, `dbSuffix` must be `db` and `environment` one of `dev`, `qa`, `prod`, `preview`,
  `local`, so that a tenant can't name a namespace of the platform. No value changes a project, a destination or a kind.
- Both Applications sync on their own (`prune`, `selfHeal`, `allowEmpty: false`, server-side apply), delete an object
  that left Git only after a confirmation (`Prune=confirm`), and have no finalizer. The app
  never takes an object of the base, and the base takes back one whose name the app used first. The
  namespaces must exist before the app syncs; Argo CD retries until they do.

### What the app may write

| Kind | Why (`app-lib` renders it) |
|---|---|
| Deployment | backend, frontend, WAF proxy |
| Service, ServiceAccount, ConfigMap | the app's own; the ServiceAccount gets no RoleBinding from the app |
| HorizontalPodAutoscaler, PodDisruptionBudget | scaling and drains |
| Job, CronJob | migrations, database backups and their check |
| StatefulSet, PersistentVolumeClaim | the in-cluster database and its backups |
| Secret | the database's user and database name (`<name>-db-credentials`), which `app-lib` renders beside the password's ExternalSecret |
| ExternalSecret | passwords from the store |
| Ingress, HTTPRoute | the way in |
| NetworkPolicy | what the app's own Pods may reach, and who may reach them (see below) |
| HealthCheckPolicy, GCPBackendPolicy | the GKE Gateway's policies |
| ServiceMonitor, PrometheusRule, PodMonitoring, Rules | metrics and alerts |

Refused: Namespace, ResourceQuota, LimitRange, Role, RoleBinding, SecretStore, every cluster-wide kind
(`ClusterRules` too) and every other namespace.

Set `namespaces.create` and `rbac.create` of `app-lib` to `false` (their default).

**The app writes its own network rules,** in its own two namespaces only. `default-deny` of the base stays: the app cannot
change or take it. But NetworkPolicies add up, so whoever holds the app's key can open that app's own network, for example
to the internet. They cannot open another tenant's: its `default-deny` still refuses what comes in.

The projects limit kinds and namespaces, not what is inside an object. Admission rules have to cover that:

- a NetworkPolicy may allow every address;
- an ExternalSecret may name a ClusterSecretStore, and an Ingress or HTTPRoute any host name;
- a ServiceMonitor may name a file of Prometheus itself, its ServiceAccount token for example, and Prometheus then sends it to
  the app. Where prometheus-operator runs, set `arbitraryFSAccessThroughSMs: {deny: true}` on the Prometheus.

### What `argocd.enabled` refuses

Values that would open a way around the projects: `defaultDeny: false`, a database namespace without `dbQuota` and
`dbLimitRange` (the app may start Pods there), a `deployer` or `drift` that is a ServiceAccount of the tenant itself (the app's Pods could
use it), and one whose name begins with `system:`.

## OpenBao's CA

`openbaoCA` holds the certificate that signed OpenBao's, in PEM form. The chart writes it as `ca.crt` of the ConfigMap
`openbao-ca` in each namespace, where the store of [`secret-store`](../secret-store/README.md) reads it. It is a base
object: the app's sync can't take it over.

## The protected label

`protected: true` labels the Namespaces, AppProjects and Applications `lodestar-platform.github.io/protected`, which
[`deletion-guard`](../deletion-guard/README.md) refuses to delete without an approval.

## Test

```bash
export RENDER_COMPARE="python3 -I /path/to/pipelines/scripts/render_compare.py"
make ci-chart-tests CHART=tenant             # HELM=/path/to/helm3 for Helm 3
```

Each row of [`renders.tsv`](../tests/tenant/reference/renders.tsv) must render the same objects as the template's
`scripts/k8s-bootstrap.sh` printed (`scripts/from-source.sh`), apart from the two annotations, which every Namespace
must have exactly, each row of
[`refused.tsv`](../tests/tenant/reference/refused.tsv) must be refused, and `scripts/upgrade-diff.sh` compares with the
last release.

A row `own-*` shows what the template's script does not print. Its reference is the chart's own render; after a meant
change write it again with `helm template svc tenant --namespace app --kube-version 1.34.0 -f <the row's files>`.
[`scripts/tenant-kind.sh`](../scripts/tenant-kind.sh) shows on a throwaway kind cluster what the two projects accept and
refuse (about 10 minutes; not run by CI).
