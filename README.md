# charts

The Helm charts of the [Lodestar platform](https://github.com/lodestar-platform). Each chart has its own version and is
released as a signed OCI chart to `ghcr.io/lodestar-platform/charts/<chart>`.

## The charts

| Chart | Kind | What it is for | Releases |
|---|---|---|---|
| [`app-lib`](app-lib/README.md) | library | the standard Kubernetes objects of a service; a project's chart depends on it | [changelog](app-lib/CHANGELOG.md) |
| [`tenant`](tenant/README.md) | component | what a cluster admin sets up once for a project in an environment, before the project deploys; optionally its Argo CD projects | [changelog](tenant/CHANGELOG.md) |
| [`secret-store`](secret-store/README.md) | component | the connection of a project to its secret store | [changelog](secret-store/CHANGELOG.md) |
| [`deletion-guard`](deletion-guard/README.md) | component | a cluster's refusal to delete what is labelled protected, without an approval | [changelog](deletion-guard/CHANGELOG.md) |

A **library** chart is not installed by itself. It gives other charts named templates. A **component** chart is
installed as it is, with your values.

## Documentation

- [Use a chart library](docs/use-a-library.md): how a project takes `app-lib`, in two pull requests.
- [Compatibility](docs/compatibility.md): what a new version may change.
- [A red upgrade diff](docs/upgrade-diff.md): what each message means and what to do.
- [Leave a library](docs/leave-a-library.md): how a project copies `app-lib` into its own chart.
- [Release a chart](docs/releases.md): versions, tags and the release.
- [AGENTS.md](AGENTS.md): what a coding agent needs here.

## Work on the charts

```bash
make tools
make check
```

`make check` also renders the charts and compares them: set `RENDER_COMPARE` first, as
[app-lib's README](app-lib/README.md#test) says.

`make tools` puts the pinned tools into `./.tools`. `make check` lints the workflows, scripts, charts, pages and the
history (for secrets). It needs Docker, for the style of the pages. CI runs the shared checks of
[`pipelines`](https://github.com/lodestar-platform/pipelines), which do more than `make check`.

A pull request title is a [Conventional Commit](https://www.conventionalcommits.org), for example
`feat(app-lib): add the service template`.

Report a vulnerability as [SECURITY.md](SECURITY.md) says. Names follow [NAMING.md](NAMING.md). The license is
[Apache-2.0](LICENSE).
