# Release a chart

Each chart is released by itself. `app-lib` version `1.2.3` has the tag `app-lib-v1.2.3`.

1. A pull request with a `feat` or `fix` commit that changes files in a chart's folder raises that chart. A commit that
   changes no chart's folder raises nothing.
2. On each push to `main`, release-please opens or updates one release pull request for each chart. It raises
   `version` in `Chart.yaml` and writes the chart's `CHANGELOG.md`. Do not edit these by hand.
3. Read the version and the changelog, then merge the release pull request.
4. The run on that merge makes the tag and a draft GitHub release.
5. The tag starts "Release charts": it waits for the CI of the commit, then packages, pushes, signs and verifies the
   chart. Look at that run: a red run means there is no chart of this version.
6. [Check the release](#before-you-publish-the-draft), then publish the draft release.

For a chosen version, for example a release candidate, end a commit message that changes the chart with
`Release-As: 1.0.0-rc.1`.

## Before you publish the draft

1. The "Release charts" run of the tag is green. It verifies the chart's signature itself.
2. The package can be pulled without a login. Run this in any directory, with your chart and version:

   ```bash
   chart=app-lib
   version=1.2.3
   empty="$(mktemp -d)"
   HELM_REGISTRY_CONFIG="${empty}/helm.json" DOCKER_CONFIG="${empty}" \
     helm pull "oci://ghcr.io/lodestar-platform/charts/${chart}" --version "${version}" --destination "${empty}"
   ```

   It must end without an error. If it fails, do not publish the draft.

## When the release run is red

1. Do not publish the draft release. There is no chart of this version to use.
2. Never move, delete or re-create the tag.
3. Fix the cause in a pull request. Release the next version, as above.
4. Only a commit that changes a file in the chart's folder raises the chart. If your fix is elsewhere, the pull request
   also needs a commit that changes the chart's folder.

## A new chart

In the same pull request as its folder, add the chart to:

- `release-please-config.json` and `.release-please-manifest.json`;
- the tag patterns of `.github/workflows/release-charts.yml`, if it is not there;
- its tests: `scripts/chart-tests.sh`, `scripts/upgrade-diff.sh` and the `charts-check` target of the `Makefile`.

A rule of the repository must protect the chart's tags before its first release.
