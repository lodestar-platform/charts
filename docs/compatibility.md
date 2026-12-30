# Compatibility

These rules say what a new version of `app-lib` may change. "For unchanged values" means: you change nothing but the
version of the library. They hold for `tenant`, `secret-store` and `deletion-guard` too.

| Change in what your chart renders, for unchanged values | Version |
|---|---|
| a label, a selector or the name of an object changes | **major** |
| a new optional value; without it nothing changes | **minor** |
| the text changes and the meaning does not | **patch** |

`app-lib/values.full.schema.json` is the schema of the merged values. A project's CI checks its values against it, so a
change of the file can turn a project red, even when the render does not change:

| Change in the full schema | Version |
|---|---|
| a key becomes required, is removed, or takes less than before (a type, a pattern, an enum, a range) | **major** |
| a new optional key, or a key takes more than before | **minor** |
| a description | **patch** |

A changed name, selector or label is major because Kubernetes cannot change some of these on a live object, or the old
object stays behind without an owner.

Before `1.0.0`, a breaking change raises the minor version. Read the changelog before every update.

The tests of each chart compare each pull request with the chart's last release, and before the first one with the
reference renders of its base commit (`scripts/upgrade-diff.sh`). A change of the first row is refused unless `Chart.yaml` and
`.release-please-manifest.json` hold a new major version, or the change is marked as breaking: see
[CONTRIBUTING](../CONTRIBUTING.md).
What to do when it is red: [A red upgrade diff](upgrade-diff.md).

The Namespaces of `tenant` are never deleted by an uninstall or an upgrade: see
[tenant](../tenant/README.md#the-namespaces-are-kept).

`deletion-guard` needs Kubernetes 1.30 or newer: its ValidatingAdmissionPolicies are `v1` from there on. A change that
refuses a request that the last version accepted is **major**.

Both Helm 3 and Helm 4 must render the same.
