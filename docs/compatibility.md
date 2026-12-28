# Compatibility

These rules say what a new version of `app-lib` may change. "For unchanged values" means: you change nothing but the
version of the library. They hold for `tenant` and `secret-store` too.

| Change in what your chart renders, for unchanged values | Version |
|---|---|
| a label, a selector or the name of an object changes | **major** |
| a new optional value; without it nothing changes | **minor** |
| the text changes and the meaning does not | **patch** |

A changed name, selector or label is major because Kubernetes cannot change some of these on a live object, or the old
object stays behind without an owner.

Before `1.0.0`, a breaking change raises the minor version. Read the changelog before every update.

The tests of each chart compare each pull request with the chart's last release, and before the first one with the
reference renders of its base commit (`scripts/upgrade-diff.sh`). A change of the first row is refused unless `Chart.yaml` and
`.release-please-manifest.json` hold a new major version, or the change is marked as breaking: see
[CONTRIBUTING](../CONTRIBUTING.md).

The Namespaces of `tenant` are never deleted by an uninstall or an upgrade: see
[tenant](../tenant/README.md#the-namespaces-are-kept).

Both Helm 3 and Helm 4 must render the same.
