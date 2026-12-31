# app-lib

A Helm library chart. It holds the standard Kubernetes objects of a service as named templates, so that one fix
reaches every project by a new version.

Each release is a signed package, `oci://ghcr.io/lodestar-platform/charts/app-lib` ([Release a chart](../docs/releases.md)). It renders the objects below.

A library chart is never installed by itself. A project's chart depends on it, by version:
[Use a chart library](../docs/use-a-library.md). From version 1.0.0 on, these rules say what a new
version may change: [Compatibility](../docs/compatibility.md).

## `app-lib.all`

A project's `templates/app.yaml` holds one line. It renders every object of the library:

```yaml
{{ include "app-lib.all" . }}
```

## What it renders

| Template | Objects | Renders when |
|---|---|---|
| `app-lib.validate-values` | none: it refuses values that cannot work, and says why | always |
| `app-lib.namespace-app` | the app's Namespace | `namespaces.create` |
| `app-lib.namespace-db` | the database Namespace | `namespaces.create`, with `postgresql.enabled` or `externalDatabase.enabled` |
| `app-lib.rbac` | Role and RoleBinding of the app's ServiceAccount | `rbac.create` |
| `app-lib.serviceaccount` | ServiceAccount | `serviceAccount.create` |
| `app-lib.configmap` | the backend's and frontend's ConfigMap | always |
| `app-lib.secret` | the app Secret, from the values | `secrets.dbPassword` or `statsPass`, without another source |
| `app-lib.externalsecret` | the ExternalSecrets of the app and the database | `secrets.externalSecret.enabled` |
| `app-lib.services` | the backend, frontend and PostgreSQL Services | frontend: `frontend.kind` is not `none`; PostgreSQL: `postgresql.enabled` |
| `app-lib.db-secret` | the Secret with the database's user, name and password, in the database namespace | `postgresql.enabled` |
| `app-lib.database-external` | a placeholder Secret for a managed database | `externalDatabase.manageSecret`, without `postgresql.enabled` |
| `app-lib.postgresql-statefulset` | PostgreSQL's StatefulSet, with its data claim | `postgresql.enabled` |
| `app-lib.db-network-policy` | the database namespace's NetworkPolicies | `postgresql.enabled` |
| `app-lib.pg-client-lib-configmap` | ConfigMap with the script both backup CronJobs source | `postgresql.enabled` and `postgresql.backup.enabled` |
| `app-lib.pg-backup-cronjob` | the daily backup CronJob and its claim | the same |
| `app-lib.pg-backup-verify-configmap` | ConfigMap with the restore check's script | the same |
| `app-lib.pg-backup-verify-cronjob` | the weekly restore check CronJob | the same |
| `app-lib.backend-deployment` | the backend's Deployment | always |
| `app-lib.frontend-deployment` | the frontend's Deployment | `frontend.kind` is not `none` |
| `app-lib.migration-job` | the migration Job | always |
| `app-lib.waf-proxy` | the WAF: ConfigMap, Deployment, Service and what guards it | `waf.enabled` |
| `app-lib.hpa` | HorizontalPodAutoscalers | `hpa.<tier>.enabled` |
| `app-lib.pdb` | PodDisruptionBudgets | always |
| `app-lib.network-policy` | the app namespace's NetworkPolicies | always |
| `app-lib.httproute` | one HTTPRoute per host | `edge.mode` is `gateway` |
| `app-lib.ingress` | Ingress | `edge.mode` is `ingress` |
| `app-lib.gke-policies` | GKE health check and backend policies | `edge.gateway.gke.enabled`, in gateway mode |
| `app-lib.servicemonitor` | ServiceMonitor of the backend's metrics | `monitoring.serviceMonitor`, flavour `prometheus-operator` |
| `app-lib.podmonitoring` | PodMonitoring of the backend's metrics | `monitoring.serviceMonitor`, flavour `gmp` |
| `app-lib.prometheusrule` | PrometheusRule: alerts and the objectives' recording rules | `monitoring.prometheusRule`, flavour `prometheus-operator` |
| `app-lib.gmp-rules` | Rules: the backend's own alerts and recording rules | `monitoring.prometheusRule`, flavour `gmp` |
| `app-lib.gmp-cluster-rules` | ClusterRules: the cluster's alerts; a cluster admin applies it | flavour `gmp` and `monitoring.gmp.clusterRules.enabled` |
| `app-lib.dashboards` | ConfigMap with the Grafana dashboards: `dashboards/` of the library and of your chart (yours wins by name) | `monitoring.dashboards.enabled` |
| `app-lib.release-test` | the Jobs and NetworkPolicies of `helm test` | `tests.enabled` |

`app-lib.all` renders all of them. The defaults are in [`values.yaml`](values.yaml). What it has no default for is the
project's: names, images, hosts, routes, sizes of the app and the database
([an example](../tests/fixture-app/values.yaml)). A project's template of one object calls `app-lib.init` first.

The ConfigMap and the Secret are hashed into the Pod annotations, so a change of their text, a comment included,
restarts the Pods.

For a project's `NOTES.txt` there are also the helpers `app-lib.dbNamespace`, `app-lib.dbHost`,
`app-lib.backendPort`, `app-lib.backendLivePath`, `app-lib.edgeRoles`, `app-lib.edgeRoutes`, `app-lib.edgeTunnelPath`
and `app-lib.migrationJobName`.

## The full schema

`values.full.schema.json` describes the merged values: your values over the library's defaults, as `app-lib.init`
leaves them, without the key `app-lib`. It is in the released package. Helm does not read it: it would check only
`values.schema.json`, and in a library that one applies to the almost empty values below `app-lib:`.

A project's CI reads it, in two ways:

- It checks the merged values of every environment against it. This is where a required key that is missing, an
  unknown key or a wrong type is found, also below `app-lib:`.
- It makes its own `values.schema.json` from it, which Helm checks before any template runs: the same schema without
  `required` for what the library has a default for, and with the key `app-lib`.

A template of your own that has values of its own adds them to the schema that your project checks against.

## Test

```bash
export RENDER_COMPARE="python3 -I /path/to/pipelines/scripts/render_compare.py"
make ci-chart-tests CHART=app-lib            # Helm 4
make ci-chart-tests CHART=app-lib HELM=/path/to/helm3
```

The comparison is `scripts/render_compare.py` of [`pipelines`](https://github.com/lodestar-platform/pipelines), at
v1.4.0 or later; it needs PyYAML. CI sets `HELM` and `RENDER_COMPARE` itself. Without `RENDER_COMPARE` the tests stop.

The tests also need `promtool`, `yq` and `kubeconform` (`make tools`; CI puts its own on `PATH`), and the Kubernetes
OpenAPI spec of that checkout of `pipelines`: run `scripts/tools.sh k8s-openapi` there once, or name the folder that
holds `k8s-openapi-<version>/` in `K8S_OPENAPI_DIR`.

What `make ci-chart-tests` checks: the renders against the source's (rules and dashboards byte for byte, but for the
meant difference that `meant` in `scripts/chart-tests.sh` names), the source's
unit tests, its rule tests with `promtool`, kubeconform on every render, that the merged values of every render are
valid against `values.full.schema.json`, that nothing of the source is left over
(`tests/reference/stays.tsv` lists what stays with a project), and `scripts/upgrade-diff.sh`: a removed or renamed
object, or a changed selector, label or claim template since the last release, is red unless the version is a major one
or the change is marked as breaking ([compatibility](../docs/compatibility.md)). It needs the whole history with its
tags, and on your machine `origin/main`. The shell tests in `tests/scripts` run with `make check`.

The unit tests render with helm-unittest's own built-in Helm in both runs, so the comparison of the whole renders is
the proof for each Helm version.

- `tests/fixture-app` has one template file for each object, under the file names of the source chart, so that the
  source's unit tests run unchanged (`tests/suites`). Its `values.schema.json` is the source's, fitted to a project
  that takes its defaults from the library (`scripts/from-source.sh`). `tests/fixture-thin` has the one `app.yaml` of a project.
- `tests/reference` holds what the source rendered, the chart `charts/app` of
  [`fullstack_template`](https://github.com/lodestar-platform/fullstack_template) at `v7.0.0`. For every row of
  `renders.tsv`, both test charts must render the same objects. One file serves Helm 3 and 4: they print the same
  objects with other blank lines. A
  `checksum/...` line is stored as `sha256 <hash>`, which the secret scan does not take for a key; the test takes
  the word out again, so the hash itself is compared.
- `scripts/from-source.sh` makes the reference, the values files and the moved tests again from the source.

## `app-lib.init`

The library has default values. Helm keeps them under the key `app-lib`, where templates do not look. `app-lib.init`
copies each one to the top level of the values, unless the project has set it. `app-lib.all` calls it.

A template of your own must call it first, because Helm decides which template renders first. Calling it more than
once changes nothing.

```yaml
{{- include "app-lib.init" . }}
```

What wins:

- Your value wins, also when it is `false`, `0` or an empty text.
- Two maps are merged key by key. A list is replaced as a whole.
- The key `global` is merged like any other.

### Switching a default off with `null`

| Where you write `null` | What happens |
|---|---|
| below `app-lib:`, in an environment file (`-f`) | the default is removed. Helm 3 and 4 agree |
| below `app-lib:`, in your chart's own `values.yaml` | Helm 3 removes the default; Helm 4 drops the `null`, so **the default comes back** |
| at the top level of an environment file, for a key that your `values.yaml` does **not** set | the value is `null`. Helm 3 and 4 agree |
| at the top level of an environment file, for a key that your `values.yaml` sets | Helm removes the key, so **the default comes back** |
| at the top level of your `values.yaml` | Helm 3 keeps the `null`; Helm 4 drops it, so **the default comes back** |

Only the first row switches a default off with every Helm. It removes the default only: a value that you set at the
top level stays. So "off" is a written value where there is one: `false`, an empty text, an empty list. For the
lifetime of a finished migration Job that is `migration.ttlSecondsAfterFinished: ""`. For the age at which the
restore check refuses a dump, `postgresql.backup.verifyMaxAgeHours: ""` takes
`monitoring.alerts.backupMaxAgeHours`. A key of the ExternalSecret is switched off with an empty text, for example
`secrets.externalSecret.keys.STATS_PASS: ""`.
