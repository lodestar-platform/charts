# Use a chart library

Your project's chart takes a library by an exact version. The package of the library is committed in your repository.
Your CI checks its signature before anything renders or scans the chart.

In the commands, replace `1.2.3` with the version you take: see the [changelog](../app-lib/CHANGELOG.md).

## The first use takes two pull requests

The base branch decides who may sign a library. So a pull request cannot add a library and its permission at once.

### Pull request 1: say who may sign

Add the library to `project.yaml`:

```yaml
chart:
  libraries:
    - {name: app-lib, repository: "oci://ghcr.io/lodestar-platform/charts", source: lodestar-platform/charts}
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

## What the check refuses

- A version range: the version is exact.
- `alias`, `condition`, `tags`, `import-values` or `enabled` on the dependency.
- Anything below `charts/` other than the declared, locked packages: no unpacked folder, no second file, no link.
- A package that is not byte for byte the signed one of the release.

The full rules and what to do when the check is red:
[`pipelines`, "Use a chart library"](https://github.com/lodestar-platform/pipelines/blob/main/docs/README.md#use-a-chart-library).

## Later updates

One pull request changes the version, `Chart.lock` and the package together. Renovate does this with the shared preset
of `pipelines`. Read the library's changelog before you merge.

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
