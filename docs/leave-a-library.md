# Leave a library

Your project copies the templates, defaults and files of `app-lib` into its own chart, and drops the dependency. The
rendered objects must stay exactly the same. Afterwards you get no more fixes of the library.

First try the other ways: [Use a chart library](use-a-library.md#when-the-library-does-not-do-what-you-need).

Run every command in the root of your project's repository, in one terminal. `charts/app` is your chart's folder.
`yq` must be on your `PATH`.

## Before you start: let the scan pass

The library brings scan exceptions of its own (annotations `checkov.io/skip…`), which the shared CI accepts from the signed package only.
Once copied, they are yours, and a pull request may not add an exception. In the profiles `standard` and `production` the
gate `iac-scan` would block step 5. In `lite` it only warns, and you can skip this section.

In a pull request of its own, write a short decision record that says why you leave the library, and add this to
`.github/gate-overrides.yaml`. Use your team, a date about two weeks ahead, and the path of your record:

```yaml
- gate: iac-scan
  context: pull_request
  mode: advisory
  reason: The pull request that copies app-lib into the chart brings the library's scan exceptions.
  owner: <your team>
  expires: <YYYY-MM-DD>
  adr: <docs/adr/NNNN-leave-app-lib.md>
```

Merge it before you go on. Until you remove it, this scan blocks no pull request, so do steps 1 to 5 soon.

## 1. Render what you have now

Do this for every environment. Use the release name, namespace and `-f` files of your deploy. Do not pass files that
hold secret values. The renders go outside the repository.

```bash
release=my-service
out="$(mktemp -d)"
for env in dev qa prod; do
  helm template "${release}" charts/app --namespace "${release}-${env}" -f "charts/app/values.${env}.yaml" >"${out}/before-${env}.yaml"
done
```

Also switch on, with `--set`, any optional part that you plan to use, so that it is compared too.

## 2. Copy the library into your chart

Unpack the committed package:

```bash
lib="$(mktemp -d)"
tar -xzf charts/app/charts/app-lib-*.tgz -C "${lib}"
```

Check that no name of a library template is taken in your chart. This must print nothing:

```bash
for f in "${lib}"/app-lib/templates/*.tpl; do
  test ! -e "charts/app/templates/${f##*/}" || printf 'taken: %s\n' "${f##*/}"
done
```

Copy the templates and files. A dashboard of yours with the same name as the library's stays yours.

```bash
mkdir -p charts/app/files charts/app/dashboards
cp "${lib}"/app-lib/templates/*.tpl charts/app/templates/
cp "${lib}"/app-lib/files/* charts/app/files/
for f in "${lib}"/app-lib/dashboards/*.json; do
  test -e "charts/app/dashboards/${f##*/}" || cp "${f}" charts/app/dashboards/
done
```

## 3. Make the copy your own

The copied templates still look for a subchart. Change three places:

```bash
printf '{{- define "app-lib.init" -}}\n{{- end -}}\n' >charts/app/templates/_init.tpl
sed -i 's/(index \.root\.Subcharts "app-lib")\.Files/.root.Files/' charts/app/templates/_file.tpl
sed -i 's/(index \.Subcharts "app-lib")\.Files/.Files/' charts/app/templates/_dashboards.tpl
```

Put the library's defaults below your values. This rewrites `values.yaml` and may lose comments and layout.

```bash
yq eval-all 'select(fileIndex == 0) * select(fileIndex == 1)' "${lib}/app-lib/values.yaml" charts/app/values.yaml >"${lib}/merged.yaml"
cp "${lib}/merged.yaml" charts/app/values.yaml
```

If a values file has a key `app-lib:`, move what is below it to the top level.

Drop the dependency. If `app-lib` is the only one:

```bash
yq -i 'del(.dependencies)' charts/app/Chart.yaml
rm charts/app/Chart.lock charts/app/charts/app-lib-*.tgz
```

If your chart has other dependencies, remove only this one. The second command writes `Chart.lock` again:

```bash
yq -i 'del(.dependencies[] | select(.name == "app-lib"))' charts/app/Chart.yaml
rm charts/app/charts/app-lib-*.tgz
helm dependency update charts/app
```

## 4. Prove that nothing changes

```bash
for env in dev qa prod; do
  helm template "${release}" charts/app --namespace "${release}-${env}" -f "charts/app/values.${env}.yaml" >"${out}/after-${env}.yaml"
  diff "${out}/before-${env}.yaml" "${out}/after-${env}.yaml" && printf 'same: %s\n' "${env}"
done
```

Every environment must print `same`, with the same `--set` options as in step 1. If there is any difference, do not
deploy. A `null` in your values can act differently now: see
[app-lib's README](../app-lib/README.md#switching-a-default-off-with-null).

A changed name or claim template of the database can leave its data behind in the old volume. The Namespaces must keep
their `helm.sh/resource-policy: keep` annotation. An identical render proves both.

Then remove the renders: `rm -r "${out}" "${lib}"`.

## 5. Finish

1. A project made from `fullstack_template`: `make ci-chart-tests` has checks that expect the library's package
   (`thin chart`, `generated values schema`, `merged values`, in `scripts/ci/tasks.sh`). Remove those three lines of
   `task_chart_tests`. `make chart-refresh` no longer applies; keep `values.schema.json` and edit it by hand.
2. Commit `charts/app` with `git add -A charts/app`, and open the pull request. `iac-scan` is red and names the copied
   files; it stops before it scans the chart. Every other check must be green. Merge and deploy as for any change.
3. Right after the merge, open another pull request. Remove the override, and the `app-lib` line from `chart.libraries` in
   `project.yaml`. Now `iac-scan` blocks again and scans the whole chart: it must be green.
