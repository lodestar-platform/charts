# deletion-guard

A cluster's own refusal to delete what is labelled protected. It is Kubernetes' ValidatingAdmissionPolicy (no webhook,
nothing that can be down), fails closed, and holds for every client: kubectl, Helm, Argo CD and cluster-admin. It needs
Kubernetes 1.34 or newer, the oldest version that our checks run against.

Each release is a signed package, `oci://ghcr.io/lodestar-platform/charts/deletion-guard`
([Release a chart](../docs/releases.md)).

## What it refuses

For an object with the label `lodestar-platform.github.io/protected` (the value does not matter):

| Request | Without an approval | With one |
|---|---|---|
| delete, also `delete --all` and a deletion of a collection | refused | accepted |
| remove the label, or change its value | refused | accepted |
| add `resources-finalizer.argocd.argoproj.io` (any suffix) to an Application | refused | refused |

The named switches (values `switches`):

| Request | Without an approval | With one |
|---|---|---|
| a listed Deployment through `scale` to 0 (`kubectl scale`) | refused | refused: that request cannot carry an approval |
| a listed Deployment patched to 0 replicas, or deleted | refused | accepted |
| the label `switches.namespaceLabel` removed from a namespace, or its value changed | refused | accepted |

## Install

```bash
helm upgrade --install deletion-guard oci://ghcr.io/lodestar-platform/charts/deletion-guard --version <version> \
  --namespace deletion-guard --create-namespace -f values.yaml
```

```yaml
approvers:
  groups: [platform-admins] # or users; a ServiceAccount is system:serviceaccount:<namespace>:<name>
switches:
  deployments:
    - {namespace: kyverno, name: kyverno-admission-controller}
```

An approver also needs the Kubernetes right to patch the object. [`values.yaml`](values.yaml) says what each value
does.

## What to label

Label what holds data or takes other objects with it: the Namespaces of tenants, CustomResourceDefinitions,
Applications, AppProjects, the StatefulSets of databases and their claims, the claim of OpenBao. Put the label into a
StatefulSet's `volumeClaimTemplates` too: Kubernetes copies it to each claim.

**Never label Pods, ReplicaSets, Jobs, or Secrets that a controller makes.** Their controllers delete and replace them
all the time: rollouts, drains, clean-ups and certificate renewals would stop.

An approval is only accepted on the kinds that the job can end: Namespaces, PersistentVolumeClaims,
CustomResourceDefinitions, Deployments, StatefulSets, Applications, AppProjects and `extraKinds`. A labelled object of
another kind is protected, but cannot be approved until its kind is in `extraKinds`.

## Approve a deletion

An approval is two annotations: `delete-approved` holds the object's own UID, so that a manifest that is copied or
applied again never carries one, and `delete-approved-at` the time. Only an approver may set or change them; anybody may
remove them. It lasts one hour.

```bash
kind=persistentvolumeclaim name=data namespace=my-app # for a Namespace or a CRD, leave -n out
uid="$(kubectl get "${kind}" "${name}" -n "${namespace}" -o jsonpath='{.metadata.uid}')"
kubectl annotate "${kind}" "${name}" -n "${namespace}" --overwrite \
  "lodestar-platform.github.io/delete-approved=${uid}" \
  "lodestar-platform.github.io/delete-approved-at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
kubectl delete "${kind}" "${name}" -n "${namespace}"
```

**When Argo CD manages the object,** it makes a deleted one again. Remove the object from Git, or pause the sync of its
Application (the root's first), before you delete it.

Take an approval back:

```bash
kubectl annotate "${kind}" "${name}" -n "${namespace}" \
  lodestar-platform.github.io/delete-approved- lodestar-platform.github.io/delete-approved-at-
```

For a switch: pause Argo CD's sync of the root application first, then Kyverno's, or Argo CD puts the replicas back at
once. Approve the Deployment, then `kubectl patch deployment <name> -n <namespace> -p '{"spec":{"replicas":0}}'`.

## The job that ends approvals

The policies have no clock. The CronJob `deletion-guard` runs every 5 minutes and removes the annotations of each
approval that is older than one hour, more than 5 minutes ahead, or whose time is missing or unreadable. So an approval
can live up to about 65 minutes. Its account may `get`, `list` and `patch` the kinds above, and a policy of its own
limits it to removing the two annotations. A NetworkPolicy lets it reach DNS and the ports 443 and 6443 only: an API
server that listens on another port behind its Service needs a rule of your own. It logs one line for each approval taken back and one for a clean run:

```text
deletion-guard: took back the approval of persistentvolumeclaims my-app/data
deletion-guard: run ok, 2 approvals seen, 1 taken back
```

A run that could not list or patch ends with an error and no `run ok` line. **While the job does not run, approvals do
not end:** alert when `run ok` stops.

## A namespace that stays in Terminating

The system's own accounts get no exception. A namespace that is deleted still needs an approval for each protected
object in it, and stays in `Terminating` until then. Find what blocks it:

```bash
namespace=my-app
kubectl get namespace "${namespace}" -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}: {.message}{"\n"}{end}'
kubectl get persistentvolumeclaims,statefulsets,deployments,applications,appprojects -n "${namespace}" \
  -l lodestar-platform.github.io/protected
```

The conditions quote the policy's message. Approve and delete each object that is listed; the namespace then ends. (Leave
out the kinds that your cluster does not have.)

## Remove the guard

The chart has no setting that turns it into a warning. The way back is to delete its bindings, which Kubernetes does not
protect:

```bash
kubectl delete validatingadmissionpolicybindings --ignore-not-found \
  deletion-guard-protect deletion-guard-approval deletion-guard-switches deletion-guard-namespaces
```

Leave `deletion-guard-job`: it refuses nothing to you, and without it the job's account could change more than approvals.

`helm upgrade` with the same values puts them back. Pause Argo CD's sync first if it manages the chart.

## What it cannot protect

- **Itself.** Kubernetes exempts ValidatingAdmissionPolicies and their bindings from admission. Keep the right to write
  them to few accounts, let Argo CD put them back, and alert on a change in the audit log.
- **Against the administrator of the cloud account,** who can always remove the policies or the whole cluster.
- **Its own job.** Whoever may delete or suspend the CronJob stops approvals from ending.
- A deletion that does not ask the API server, such as of the disk behind a volume.
- A request is judged on the label as it stands: an object that was never labelled is not protected.

## Test

```bash
export RENDER_COMPARE="python3 -I /path/to/pipelines/scripts/render_compare.py"
make ci-chart-tests CHART=deletion-guard      # HELM=/path/to/helm3 for Helm 3
scripts/deletion-guard-kind.sh                # on a throwaway kind cluster, charts-proof; not in CI
```

The render tests compare with the chart's own references in
[`tests/deletion-guard/reference`](../tests/deletion-guard/reference/renders.tsv). After a meant change, write them
again:

```bash
helm template svc deletion-guard --namespace app --kube-version 1.34.0 -f deletion-guard/ci/identity.yaml \
  >tests/deletion-guard/reference/identity.render
helm template svc deletion-guard --namespace app --kube-version 1.34.0 -f deletion-guard/ci/identity.yaml \
  -f deletion-guard/ci/switches-values.yaml >tests/deletion-guard/reference/switches.render
```
