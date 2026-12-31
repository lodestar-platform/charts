# Use a chart library

Your project's chart takes a library by an exact version. The package of the library is committed in your repository.
Your CI checks its signature before anything renders or scans the chart.

In the commands, replace `1.2.3` with the version you take: see the [changelog](../app-lib/CHANGELOG.md). `charts/app` is
your chart's folder.

You need the shared CI of `pipelines` at 1.5.0 or later. Versions before 1.4.3 refuse the scan exceptions that the library
brings, and before 1.5.0 a changed library does not block every project. Update it first, in a pull request of its own.

## The first use takes two pull requests

The base branch decides who may sign a library. So a pull request cannot add a library and its permission at once.

### Pull request 1: say who may sign

Add the library to `project.yaml`:

```yaml
chart:
  libraries:
    - {name: app-lib, repository: "oci://ghcr.io/lodestar-platform/charts", source: lodestar-platform/charts}
```

Your deploy sets the digest of your own image, but CI renders the chart without a deploy. Give it a placeholder in
`charts/app/ci/identity.yaml`. CI reads this file from the base branch, so it belongs in this pull request:

<!-- example:identity -->
```yaml
images:
  backend:
    digest: sha256:0000000000000000000000000000000000000000000000000000000000000000
```

The library's workloads have a CPU request and no CPU limit, by design: a limit only slows a container down. Kubescape
asks for one, so say in `infra/security/config.yaml` that your project accepts this. It too counts from the base branch:

```yaml
exceptions:
  kubescape:
    - id: C-0270
      reason: no CPU limit by design, a limit only throttles
```

Merge it.

### Pull request 2: add the dependency

Add the dependency to your chart's `Chart.yaml`:

```yaml
dependencies:
  - {name: app-lib, version: 1.2.3, repository: "oci://ghcr.io/lodestar-platform/charts"}
```

Then fetch the package, and commit `Chart.yaml`, `Chart.lock` and `charts/app-lib-1.2.3.tgz`:

```bash
helm dependency update charts/app
git add charts/app/Chart.yaml charts/app/Chart.lock charts/app/charts/app-lib-1.2.3.tgz
```

The dependency alone renders nothing. Two files of the same pull request switch the library on.

**`charts/app/templates/app.yaml`** is one line, and renders every object of the library:

```yaml
{{ include "app-lib.all" . }}
```

**`charts/app/values.yaml`** says what only your project can know. This is the smallest example that works: a backend with
its own PostgreSQL in the cluster, no frontend, and passwords from External Secrets. Everything else has a default in the library's
[`values.yaml`](../app-lib/values.yaml); you set a key only to change it. A test of this repository renders this example.

<!-- example:values -->
```yaml
environment: dev
frontend:
  kind: none
images:
  backend:
    repository: ghcr.io/you/my-service-backend
    tag: "0.1.0" # the deploy sets the digest
edge:
  hosts:
    root: my-service.example.com
resources:
  backend: {requests: {cpu: 200m, memory: 512Mi}}
  migration: {requests: {cpu: 100m, memory: 256Mi}}
  postgresql: {requests: {cpu: 250m, memory: 512Mi}}
  pgBackup: {requests: {cpu: 100m, memory: 256Mi}}
config:
  DB_NAME: my_service
secrets:
  dbUser: my_service
  externalSecret:
    enabled: true
    secretStoreRef: {name: openbao} # your SecretStore: the passwords come from it
    remoteKeyTemplate: "my-service-{key}" # how a secret is called in the store
postgresql:
  image: &postgres # pin it: take the digest of the version you use
    repository: postgres
    tag: 16-alpine
    digest: sha256:f2f98726820d0342055351c6e9d36e705f5bfffb3dd53ff556325114b08afb6d
  clientImage: *postgres
  auth: {user: my_service, database: my_service}
```

With this example the store holds three secrets: `my-service-db-password`, `my-service-db-user` and
`my-service-stats-pass`. The database runs in a namespace of its own: the app's namespace with `-db`
at the end. It needs a SecretStore of the same name there too.

The namespaces and the stores must exist before the first deploy. A cluster admin makes them, for example with the charts
[`tenant`](../tenant/README.md) (both namespaces) and [`secret-store`](../secret-store/README.md) (one release in each
namespace). A store of that chart is named after its kind: `openbao`, `secret-manager` or `infisical`.

Look at the result before you commit. The list must not be empty:

```bash
helm template my-service charts/app | grep '^kind:' | sort | uniq -c
```

### If your chart has templates already

The library brings its own Deployments, Services, ConfigMaps, network policies and more:
[the list](../app-lib/README.md#what-it-renders). Remove your template of an object that the library renders, and keep the
others beside `app.yaml`. Two objects with the same kind and name make the install fail.

**Is the chart installed somewhere?** Then compare the renders before and after for every environment, names and
`selector` first. Kubernetes cannot change the selector of a live Deployment or StatefulSet, and a renamed StatefulSet
starts with an empty volume. If they differ, plan the move as a migration with a backup, not as an upgrade.

### Check your values against the library's schema

The package holds `values.full.schema.json`, the schema of the merged values. Helm does not read it by itself:
[The full schema](../app-lib/README.md#the-full-schema) says how a project uses it. A project made from
`fullstack_template` has this built in (`make chart-refresh`).

## What the check refuses

- A version range: the version is exact.
- `alias`, `condition`, `tags`, `import-values` or `enabled` on the dependency.
- Anything below `charts/` other than the declared, locked packages: no unpacked folder, no second file, no link.
- A package that is not byte for byte the signed one of the release.

A pull request with such a package is blocked in every profile, `lite` too, and so is a release of your chart. The gate is
`chart-libraries`, and no setting of your project switches it off. It needs `pipelines` 1.5.0 or later: with an older one
the check only warns in `lite`.

The full rules and what to do when the check is red:
[`pipelines`, "Use a chart library"](https://github.com/lodestar-platform/pipelines/blob/main/docs/chart-libraries.md).

## Later updates

One pull request changes the version, `Chart.lock` and the package together. Renovate does this with the shared preset
of `pipelines`. Read the library's changelog before you merge. A project made from `fullstack_template` also runs
`make chart-refresh` and `make ci-chart-tests`, as in step 5 [below](#go-back-to-the-previous-version).

**See what the update changes.** Render each environment on `main` and on the branch of the pull request, from the
repository's root, and compare:

```bash
out="$(mktemp -d)"
branch="$(git branch --show-current)"
git switch main
helm template my-service charts/app --namespace my-service-dev -f charts/app/values.dev.yaml >"${out}/before.yaml"
git switch "${branch}"
helm template my-service charts/app --namespace my-service-dev -f charts/app/values.dev.yaml >"${out}/after.yaml"
diff -u "${out}/before.yaml" "${out}/after.yaml"
```

The labels with the version of the library may differ. Look for objects that are gone or renamed, and for changed
`selector`, `serviceName` and `volumeClaimTemplates`.

**Such a change cannot be upgraded.** Kubernetes refuses it on a live object, and the deploy fails. Only a major version of
the library may bring one, and its changelog says so. Stay on the version you have until you have planned the move, and try
it on `dev` first:

1. Make a backup of the database, and check that it can be restored.
2. For a Deployment: delete it, then deploy. The app is down until its new Pods run.
3. For a StatefulSet with the same name: delete it, then deploy. Its volume claims stay, and the new one takes them, as long
   as the claim's name is the same and the StatefulSet has no `persistentVolumeClaimRetentionPolicy` that deletes them.
4. For a StatefulSet with a new name: it starts with an empty volume. Restore the backup into it.

## Go back to the previous version

Do this in one pull request, in your project's repository. `charts/app` is your chart's folder.

1. Read the library's changelog between the two versions. A major version may have changed names or selectors, so
   going back changes them again. Kubernetes cannot change some of these on a live object.
2. In `charts/app/Chart.yaml`, set the previous `version` of the dependency.
3. Remove the values that only the newer version knows.
4. From the repository's root, fetch the package. This needs the network:

   ```bash
   helm dependency update charts/app
   ls charts/app/charts
   ```

   `Chart.lock` now names the previous version. Only the previous package of the library may be listed. If the newer
   one is still there, remove it with `git rm`.
5. A project made from `fullstack_template` writes its schema and snapshots again, and runs its chart tests, from the
   repository's root:

   ```bash
   make chart-refresh
   make ci-chart-tests
   ```

   In another project, run your own chart tests.
6. Read the diff, then commit all of it:

   ```bash
   git add -A charts/app
   git diff --cached --stat
   git commit -m "fix(chart): go back to the previous app-lib"
   ```

7. Open the pull request. Deploy as for any change.

Renovate may propose the newer version again. Do not merge that until the problem is solved.

## When the library does not do what you need

Try these, in this order:

1. Set a value.
2. Add a template of your own to your chart.
3. Ask for a switch in the library (open an issue here).
4. Stay on an older version of the library for a while.
5. Copy the templates into your chart and drop the dependency: [Leave a library](leave-a-library.md).

Do not define a named template of the library again in your chart. Helm's load order decides which one wins.
