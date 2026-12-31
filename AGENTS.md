# AGENTS.md

## What this is

The Helm charts `app-lib` (a library), `tenant`, `secret-store` and `deletion-guard`, which projects take as signed OCI
packages. A library is changed in this repository and nowhere else. The repository is public; change it by pull request.

## Where to read

| Task | Read |
|---|---|
| a change of `app-lib` and its tests | [app-lib/README.md](app-lib/README.md#test) |
| whether a change breaks an upgrade | [docs/compatibility.md](docs/compatibility.md) |
| a red upgrade diff | [docs/upgrade-diff.md](docs/upgrade-diff.md) |
| a release, or a new chart | [docs/releases.md](docs/releases.md) |
| how a project takes a library | [docs/use-a-library.md](docs/use-a-library.md) |
| a pull request and its title | [CONTRIBUTING.md](CONTRIBUTING.md) |
| a name | [NAMING.md](NAMING.md) |

## Commands

```bash
make tools                          # once: the pinned tools into ./.tools (needs the network)
export RENDER_COMPARE="python3 -I /path/to/pipelines/scripts/render_compare.py"   # needs PyYAML
export K8S_OPENAPI_DIR=/path/to/pipelines/.tools/opt   # for app-lib; filled by its `scripts/tools.sh k8s-openapi`
make ci-chart-tests CHART=app-lib   # one chart: app-lib, tenant, secret-store or deletion-guard
make charts-check                   # helm lint and the chart tests of all four
make docs-check docs-style-check    # the pages (needs Docker; the first run downloads the checker)
make check                          # all the checks here (needs Docker); CI runs more
```

The chart tests run with `HELM=/path/to/helm3` too: CI runs Helm 3 and Helm 4. The upgrade diff needs the release tags
and `origin/main`.

## Always

- **Put `!` in the pull request title for a breaking change.** The squash merge keeps only the title, and the upgrade
  diff reads it.
- **Treat a change of rendered output as red until you have explained it.** The tests compare every render with a
  reference: the objects of the source chart, or the chart's own render where the source has none. A meant difference
  is named in `scripts/chart-tests.sh`; say its version level ([compatibility](docs/compatibility.md)).
- **Give a new refusal (`fail` or `required`) in `tenant`, `secret-store` or `deletion-guard` a row in `refused.tsv`.**
- **Keep test chart templates as `*.tmpl`** in `tests/fixture-app`: the scans would read them as manifests.

## Ask first

- A change that renames an object or changes a label, selector or claim template.
- A change to the signing or release workflow, or to who may sign.

## Never

- Edit a chart's `version` or `CHANGELOG.md`: release-please writes both, in one release pull request for each chart.
- Edit a `.render` file or a test in `tests/suites` to make a test pass: `scripts/from-source.sh` writes them from the
  source. The `own-*.render` of `tenant` and those of `deletion-guard` come from `helm template`. By hand: no check
  sees such an edit.
- Move, delete or re-create a release tag.
- Put a secret or a real value into a values file or a test: the repository is public.
