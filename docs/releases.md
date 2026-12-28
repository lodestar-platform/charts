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
6. Publish the draft release.

For a chosen version, for example a release candidate, end a commit message that changes the chart with
`Release-As: 1.0.0-rc.1`.

## A new chart

In the same pull request as its folder, add the chart to:

- `release-please-config.json` and `.release-please-manifest.json`;
- the tag patterns of `.github/workflows/release-charts.yml`, if it is not there;
- its tests: `scripts/chart-tests.sh`, `scripts/upgrade-diff.sh` and the `charts-check` target of the `Makefile`.

A rule of the repository must protect the chart's tags before its first release.
