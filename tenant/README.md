# tenant

What a cluster admin sets up once for a project in an environment, before the project deploys. It is the admin
bootstrap of [`fullstack_template`](https://github.com/lodestar-platform/fullstack_template) (`infra/k8s/bootstrap`
at `v7.0.0`), moved here with one difference: its Namespaces are kept (below).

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

The app namespace is `namespace`, else `<release>-<environment>`; the database's adds `-<dbSuffix>`.

The script of the template also prints the app's own Role and RoleBinding, its ServiceAccount and its
`ClusterRules`. Those are objects of the app, not of this chart: [`app-lib`](../app-lib/README.md) renders them.

## Use

Render it and apply it as a cluster admin:

```bash
helm template tenant ./tenant -f values.dev.yaml --set release=my-service >tenant.yaml
kubectl apply -f tenant.yaml
```

- Set `release`. Without it the namespaces are `-<environment>`, which the cluster refuses.
- Set `deployer.name`. The default, `your-deployer`, is a placeholder that nothing refuses: it binds no real identity.
- The chart does not check the form of `release` and `namespace` (the template's script does).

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
