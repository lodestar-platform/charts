# A red upgrade diff

`scripts/upgrade-diff.sh` compares a chart with its last release. It is part of the chart tests, here and in CI. It is
red when an upgrade would break, or when it has nothing to compare with.

This page is for a change of a chart in this repository. To see what a new version changes in your own project, read
[Later updates](use-a-library.md#later-updates).

## Reproduce it

Run these in the root of this repository. `make tools` must have run once.

```bash
git fetch origin
git fetch --tags
```

For `tenant`, `secret-store` or `deletion-guard`:

```bash
PATH="${PWD}/.tools/bin:${PATH}" scripts/upgrade-diff.sh tenant
```

For `app-lib`, run its chart tests. Set `RENDER_COMPARE` first, as [app-lib's README](../app-lib/README.md#test) says.

```bash
make ci-chart-tests CHART=app-lib
```

On your machine the script does not read a pull request's title. It reads the commits since the last release. So a
break that only the title marks is red here and allowed in CI.

## Something would break

The script lists what differs, then ends with:

```text
upgrade-diff: against <baseline>, the changes above break an upgrade, and the next version is not a major one. ...
```

| Line above it | Meaning |
|---|---|
| `<object>: removed or renamed` | an object of the release is not rendered any more under this kind, namespace and name |
| `<object>: labels changed`, `podLabels changed` | the labels of the object or of its Pods differ |
| `<object>: selector changed` | what the object selects or targets differs |
| `<object>: claims changed` | a volume claim or claim template differs |
| `<object>: serviceName changed` | the Service name of a StatefulSet differs |
| `<row> of <tag>: the chart cannot render the release's values: ...` | values that worked with the release now fail |
| `<row> of <tag>: the library cannot render the release's fixture: ...` | the same, for `app-lib` |

Choose one:

1. **Undo the change.**
2. **Put it behind a new optional value.** Without the value nothing changes. This is a minor version.
3. **Declare it breaking.** Put `!` in the pull request's title, `type(scope)!: what changes`. The next version is then
   a major one. Editing the title starts a new run; "Re-run jobs" on an older run reads the old title.

[Compatibility](compatibility.md) says which change is which. When the break is allowed, the script says
`allowed:` and why.

## No baseline

These messages mean that nothing was compared.

| Message starts with `upgrade-diff:` | What to do |
|---|---|
| `no baseline: not a git checkout, ...` | run it in a clone of the repository |
| `no baseline: a shallow repository hides releases and commits ...` | `git fetch --unshallow --tags` |
| `no baseline: the base commit's manifest names <chart> <version>, and there is no tag <chart>-v*` | the clone has no tags: `git fetch --tags` |
| `no baseline: no merge-base with origin/main` | `git fetch origin` |
| `no baseline: the base commit <sha> is not here` | `git fetch origin` |

A clone without tags can also pass without comparing with a release. Check that the last line names the release's tag
as the baseline.

Other `no baseline` messages name a missing or empty reference file, or a render with no object. Restore that file, or
look at why the chart renders nothing.
