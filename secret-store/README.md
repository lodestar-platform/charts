# secret-store

The connection of a namespace to its secret store, for the
[External Secrets Operator](https://external-secrets.io), which a cluster admin installs first. It replaces the three
store files of [`fullstack_template`](https://github.com/lodestar-platform/fullstack_template)
(`deploy/external-secrets` at `v7.0.0`) and renders the same.

Each release is a signed package, `oci://ghcr.io/lodestar-platform/charts/secret-store` ([Release a chart](../docs/releases.md)).
From version 1.0.0 on, these rules say what a new version may change: [Compatibility](../docs/compatibility.md).

## Kinds

`kind` is required.

| `kind` | Renders | Set | Needs beside it |
|---|---|---|---|
| `secret-manager` | ServiceAccount `external-secrets`, SecretStore `secret-manager` | nothing | Workload Identity on GKE, with Secret Accessor for that ServiceAccount |
| `openbao` | ServiceAccount `external-secrets`, SecretStore `openbao` | `openbao.role`, and `openbao.server` for another address | the KV v2 engine `apps`, a role and policy of that name, the ConfigMap `openbao-ca` with `ca.crt` |
| `infisical` | SecretStore `infisical` | `infisical.hostAPI`, `infisical.projectSlug`, `infisical.environmentSlug`, and `infisical.secretsPath` for another folder | the Secret `infisical-universal-auth` with `clientId` and `clientSecret`, created by hand, never in git |

`openbao.server` is `https://openbao-active.openbao.svc:8200` by default. `openbao.ca.enabled: false` leaves the CA out: for a
server whose certificate is trusted already, or for `http` on a test cluster. `openbao.path`, `mountPath` and `audience`
name another engine, auth mount and audience.

## Use

One release for each namespace that has ExternalSecrets:

```bash
helm upgrade --install secret-store ./secret-store --namespace my-service-dev --set kind=secret-manager
```

- The objects name no namespace: they go into the one of the release.
- Another `kind` in an upgrade removes the old store and adds the new one.
- A store that was applied by hand before must be deleted first, or Helm refuses to take it over.

## Test

```bash
export RENDER_COMPARE="python3 -I /path/to/pipelines/scripts/render_compare.py"
make ci-chart-tests CHART=secret-store       # HELM=/path/to/helm3 for Helm 3
```

Each row of [`renders.tsv`](../tests/secret-store/reference/renders.tsv) must render the same objects as the
template's file for it (`scripts/from-source.sh`), each row of
[`refused.tsv`](../tests/secret-store/reference/refused.tsv) must be refused, and `scripts/upgrade-diff.sh` compares
with the last release.

`ci/crds` holds the schema of SecretStore, made from the pinned source in `ci/crds/sources.tsv`; CI checks it and
validates every render against it.
