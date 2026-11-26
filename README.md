# sovereign-platform-scw

A runnable reference for **jurisdiction as a first-class, member-state-granular
field on a tenant** — reconciled into namespace labels, storage allow-lists
and secret backends, refused at admission, and provable by a
CLI that cites the manifests.

The headline demo is an **intra-EU denial**: a regulated French tenant is
refused placement in Amsterdam. Both clusters are in the EU. Both are
GDPR-compliant. The workload is still refused.

> "EU-compliant" is not an answer to "which jurisdiction?"

Blog post: [`blog/eu-compliant-is-not-a-jurisdiction.md`](blog/eu-compliant-is-not-a-jurisdiction.md)

---

## Try it in two minutes, with no cloud account

```bash
make audit     # structured JSON audit of the manifests, no cluster needed
make prove     # human-readable residency proof for team-data-platform
make score     # the "sovereignty score", as a jq expression
```

Then the real thing, on two local clusters:

```bash
make kind-up-full  # build + load the reconciler, then two planes: sov-fr, sov-nl
make demo          # the fr -> nl denial
make kind-down
```

`make kind-up` on its own skips the reconciler image, which is fine for the
denials: they are enforced by Kyverno and the CRD, not by the agent. Use
`kind-up-full` when you want jurisdiction projected continuously.

Both wait for Kyverno, because a plane without it admits anything. On a slow
machine, or on a cluster resettling after the container runtime restarted, raise
the wait: `KYVERNO_WAIT=600s make kind-up`.

## Layout

```
crds/tenant.yaml          the primitive: jurisdiction as a member state
tenants/                  three tenants covering the matrix
tenants/invalid/          a tenant that exists to be rejected
planes/<j>/               each plane's statement of its own jurisdiction
policies/                 four Kyverno policies; all four are load-bearing
audits/                   the audit CLI -- built first, on purpose
reconciler/               in-plane Go agent; Decide() is pure and unit-tested
demo/                     the fr -> nl denial
kind/                     local two-plane substrate; lib.sh is unit-tested
infra/modules/            kapsule-cluster, vcluster-fleet, data-plane, control-plane
infra/envs/scaleway/      one root module per plane
hack/                     version and lock-file guards run by `make test` and CI
blog/                     the post this repo accompanies
DEGRADATION.md            per-component survival horizon
```

## Why the reconciler runs inside each plane

The obvious design is a central operator on the control plane holding a
kubeconfig per jurisdiction. It is less code and it is the usual pattern. It
also stores admin credentials for every jurisdiction on one cluster, which
makes auditor question 3 — *can anyone outside the boundary reach an admin
credential?* — answer **yes, for all of them at once**. It contradicts the
one-way-arrow property the whole degradation horizon rests on.

So the reconciler runs in the plane it serves:

```
CONTROL PLANE                       DATA PLANE (fr)
  Tenant CRs in git                   ┌──────────────────────────┐
                                      │ Flux          pulls git  │
  holds NO data-plane      ◀── pull ──│ reconciler    projects   │
  credentials                         │               labels     │
  opens NO inbound                    │ plane-identity: fr       │
  connection                          └──────────────────────────┘
```

Consequences worth stating:

- Each plane holds only its own credentials. Losing the control plane does not
  stop a plane reconciling; it stops new commits being *authored*.
- One git repository describes every plane, so each agent ignores most of what
  it reads. A tenant pinned to `nl` is skipped by the FR agent, not rejected.
- **The agent sources the jurisdiction label from its own `plane-identity`
  ConfigMap, never from the Tenant.** They are equal on the path where a label
  gets written, but reading it from the Tenant would let a tampered git mirror
  supply a jurisdiction that matched the wrong plane — and the residency policy
  would then compare the forged value and admit it. There is a test that
  brute-forces this invariant across every plane/tenant combination.
- ArgoCD on the control plane manages control-plane-local resources only.
  Registering a data-plane cluster with it gives up the property above.

## How enforcement works

```
CONTROL PLANE                        DATA PLANES
reads the Tenant CR                  never sees a Tenant CR
decides that fr != nl matters        knows only its own name
      │                                     ▲
      └──── projects a namespace label ─────┘
```

Three residency policies compare two strings: the namespace's jurisdiction
label against the plane's own `plane-identity` ConfigMap. No parsing, no
cross-cluster lookups, effectively no false-positive surface.

The fourth policy, `residency-label-integrity`, is what stops a tenant forging
that label. **Without it the other three are decorative.** The audit CLI raises
a critical finding if it is missing:

```bash
$ rm policies/residency-label-integrity.yaml && make audit
critical/LABEL_FORGEABLE: any namespace editor can forge the jurisdiction
label and bypass every residency policy
```

## Two denials, two layers

| Layer | Where | Mechanism | Demo |
|---|---|---|---|
| Tenant definition | Control plane | CEL in the CRD — no webhook, no controller | `kubectl apply -f tenants/invalid/team-bad-dr.yaml` |
| Workload placement | Data plane | Kyverno label-vs-label | `./demo/deny-fr-to-nl.sh` |

**The placement demo needs two planes**, and that is not an accident of how it
was written: three of its four denials happen in the *other* plane, because the
claim being made is that one plane refuses what another accepts. `make kind-up`
builds both for free. Against real infrastructure it means two applied roots,
and the contexts can be named outright rather than by the kind convention:

```bash
SOVEREIGNTY_FR_CONTEXT=admin@sovereignty-data-fr \
SOVEREIGNTY_NL_CONTEXT=admin@sovereignty-data-nl \
  ./demo/deny-fr-to-nl.sh
```

With one plane the script stops before asserting anything and says so. It used
to run anyway and report the missing context as a policy refusal.

## Terraform

### Runbook: bringing up a real plane on Scaleway

Nothing in `infra/` had ever been applied, so the values in it were guesses
until the first run. Follow this in order; step 0 exists because the first
guess to fail was a Kubernetes version that no longer exists.

**0. Credentials, then ask the API what is real.** Read-only, creates nothing:

```bash
export SCW_ACCESS_KEY=SCW...                      # IAM > API keys
export SCW_SECRET_KEY=...                         # never commit either
export SCW_DEFAULT_PROJECT_ID=...
export TF_VAR_project_id="$SCW_DEFAULT_PROJECT_ID"

make preflight                                    # fr only
PLANES="fr nl" make preflight                     # both planes
```

It checks the key, the Kubernetes versions the region offers *today*, whether
the CNI is available for that version, whether the node type exists and is not
in shortage in that zone, and whether a registry namespace already exists. Set
`k8s_version` and `node_type` from what it prints:

```bash
export TF_VAR_k8s_version=1.36
export TF_VAR_node_type=DEV1-M
```

**1. The cluster, on its own.** The `kubernetes` and `helm` providers are
configured from this cluster's own outputs, so they cannot be resolved before
it exists:

```bash
cd infra/envs/scaleway/data-plane-fr
terraform init
terraform apply -var-file=first-apply.tfvars \
  -target=module.data_plane.module.cluster \
  -target=module.data_plane.scaleway_registry_namespace.plane
```

Both targets, not just the cluster: the registry lives in the data-plane module
rather than inside the cluster module, and step 2 needs its endpoint. Everything
targeted here is a pure Scaleway resource, so this run needs no working
`kubernetes` or `helm` provider -- which is the entire reason it is a separate
run.

`first-apply.tfvars` keeps run 1 lean: two nodes, an autoscaler ceiling of
four, no Flux repo. Keep passing it on later applies: without it `max_nodes`
returns to the module default of 10 and `delete_additional_resources` to
`false`, which raises the bill's ceiling and makes the next teardown leave
volumes behind.

**2. Push the reconciler into *this plane's* registry.** The default
`reconciler_image` points at `ghcr.io/REPLACE-ME` and does not exist. Step 1
created a registry namespace in this region, which is where the image belongs:
an image pulled from outside the boundary is a component that touches tenant
data from outside the boundary, and it is the dependency that ends at the next
node replacement (see [`DEGRADATION.md`](DEGRADATION.md)).

```bash
SCW_REGISTRY="$(terraform output -raw registry_endpoint)"
docker login "$SCW_REGISTRY" -u nologin --password-stdin <<<"$SCW_SECRET_KEY"
SCW_REGISTRY="$SCW_REGISTRY" make -C ../../../.. reconciler-push
export TF_VAR_reconciler_image="$SCW_REGISTRY/sovereignty-reconciler:v0.3.0"
```

`reconciler-push` cross-builds for `linux/amd64`. Kapsule nodes are amd64, and
a native build on an arm64 laptop produces an image that runs perfectly in
local kind -- whose nodes are containers on that same laptop -- and fails on
Kapsule with `exec /reconciler: exec format error`. The local demo cannot catch
this, so the Dockerfile cross-compiles and the Makefile names the platform.

**3. The Tenant CRD, before the agent that watches it.** This looks like it
belongs with the other manifests in step 5, and putting it there is how the
first live plane ended up with a reconciler restarting every ten seconds:

```bash
terraform output -raw kubeconfig > /tmp/kubeconfig-fr   # outside the repo
export KUBECONFIG=/tmp/kubeconfig-fr
kubectl apply -f ../../../../crds/tenant.yaml
```

controller-runtime cannot build an informer for a kind the API server has never
heard of. It retries rather than giving up, logging `if kind is a CRD, it should
be installed before calling Start`, and the manager eventually exits -- so the
agent crash-loops until the CRD appears. Applying it here costs nothing and
removes the race.

**4. The rest of the plane.**

```bash
terraform apply -var-file=first-apply.tfvars
```

**5. Policies and tenants**, which Terraform deliberately does not own (see the
table below):

```bash
cd ../../../..                                          # the repo root
kubectl apply -f tenants/
kubectl apply -f policies/
```

That kubeconfig is a cluster-admin credential and lives in Terraform state.
Delete the file when you are done, and note that cluster-admin still cannot
write a jurisdiction label: `residency-label-integrity` names the one
identity that can -- the in-plane reconciler -- and cluster-admin is
deliberately not it. These applies do not need to be: `tenants/` are Tenant
objects, and the labels are projected by the reconciler afterwards.

**6. Prove it from the cluster rather than from the files.** This is the mode
of the audit CLI that had never run against a live cluster:

```bash
./audits/audit.sh --from-cluster                      # the current context
./audits/audit.sh --from-cluster --context <fr> --context <nl>   # both planes
```

With neither `--context` nor `SOVEREIGNTY_CONTEXT_PREFIX` it reads the current
context only, and says so on stderr. It used to scan *every* context in the
kubeconfig, which meant an audit of one plane reached into unrelated clusters,
and two clusters claiming the same jurisdiction overwrote each other in the
snapshot. A report that names jurisdictions cannot be assembled from clusters
the operator did not mean to include. For the same reason Tenants are read
from the *first* `--context`, by name, rather than from whatever the
kubeconfig's current context happens to be -- and each plane's Kyverno
policies are read from that plane, so a tenant is judged by the enforcement in
its own jurisdiction. (They used to be read once and credited to every plane:
a missing or weakened policy on NL was invisible whenever FR was the context
read.) Each entry in the report's `planes` carries its own `policies` and
`policiesOrigin`.

Citations in cluster mode name the object that was audited, not a file:

```
cluster://admin@sovereignty-data-fr/tenants.sovereignty.liquidreply.io/team-research@48213#spec.jurisdiction.primary
```

-- context, resource, name, the `resourceVersion` that was read, and the field.
A reader can check it with a `get` against that context; if the
`resourceVersion` has moved on, the object has changed since the audit. The
report's `source` lists the clusters read and `sourceKind` says `cluster`, so a
cluster citation cannot be mistaken for a path in this repo. `--from-dir` keeps
`file:line`, which is true there.

It also exits 2, not 0, when it audits zero tenants. With no tenants the FAIL
count is zero as well, so the old exit test called that a pass -- and in cluster
mode that is the likely case rather than a corner one, because the CRD may not
be applied yet or the context may be the wrong cluster.

Then `data-plane-nl`, with its own state and its own registry. The only
difference between the two roots is one variable -- which is the argument the
whole repo is making, so it is worth doing second rather than never.

**7. Tearing the plane down, which is part of the claim.** "The data can be
removed from this jurisdiction" is an assertion about this step, so it gets a
step rather than an afterthought.

```bash
terraform destroy -var-file=first-apply.tfvars
```

Two things go wrong, both found the first time it was run for real:

*The tenant namespaces carry `prevent_destroy`* and will stop the destroy dead.
That guard is doing its job -- a plane holding tenant data should not be
removable by one wrong command -- so releasing it is deliberately a separate,
explicit act:

```bash
# one per tenant; `terraform state list | grep kubernetes_namespace` prints them
terraform state rm 'module.data_plane.module.fleet.kubernetes_namespace.vcluster["team-research"]'
```

*The Kyverno uninstall never finishes.* `helm uninstall --wait` blocks for the
full release timeout and fails with `timed out waiting for the condition`,
because deleting the admission controller removes the only thing that reaps
Kyverno's own reports and webhook configurations. Do not wait it out; the
release lives inside a cluster that is about to cease to exist:

```bash
terraform state rm module.data_plane.helm_release.kyverno
terraform destroy -var-file=first-apply.tfvars
```

`state rm` on a Helm release here forgets a bookkeeping record and nothing else.
`state rm` on the cluster, pool or private network would do the opposite: leave
a resource billing with nothing tracking it. The distinction is the whole reason
this is written down rather than left as folklore.

**Then check for strays.** `delete_additional_resources` governs whether
Scaleway reclaims the volumes the CSI driver provisioned. It defaults to
`false`, which is correct for a plane holding tenant data and wrong for an
ephemeral one, so `first-apply.tfvars` sets it `true`. StatefulSet volumes
survive a `helm uninstall` by design either way:

```bash
scw block volume list zone=fr-par-1
```

Anything with status `available` and no references is attached to nothing and
still billed. The first FR teardown left two such volumes behind, named after a
cluster that no longer existed.

### Why one root module per plane

Each plane keeps its own state. Three reasons, in order of importance:

1. **Blast radius.** A mistake in the NL plane cannot roll back FR.
2. **State residency.** Terraform state lists every tenant, its jurisdiction
   and its data class. That inventory is itself sensitive and arguably belongs
   in the jurisdiction it describes. Separate roots let you put each state file
   in a bucket in the matching country.
3. **Provider bootstrapping.** The `kubernetes` and `helm` providers are
   configured from a cluster created in the same apply, so the first run is
   two-stage (`-target` the cluster, then apply). This is a standard Terraform
   limitation, not a quirk of this repo, and it is contained per plane.

### What the Terraform does and does not apply

| Applied by Terraform | Applied by kubectl / ArgoCD |
|---|---|
| Kapsule clusters, node pools, VPC | `crds/tenant.yaml` |
| Helm: Kyverno, ArgoCD, cert-manager | `policies/*.yaml` |
| `plane-identity` ConfigMap (derived from the region) | `tenants/*.yaml` |
| Tenant namespaces, quotas, network policies | |

The split is deliberate: Terraform owns anything that needs a cloud API or
must be derived from the real region; custom resources are GitOps'd, because
`kubernetes_manifest` requires the CRD to exist at plan time.

### Running Terraform against a plane with policies installed

`residency-label-integrity` permits exactly **one** identity to write the
jurisdiction label: `sovereignty-reconciler`, the in-plane agent. Not
`cluster-admin`, and not a bootstrap account for Terraform's benefit. An
operator holding the cluster's own admin credential cannot write it, and
`demo/deny-fr-to-nl.sh` step 3b asserts that.

That is only possible because **Terraform does not write the label.** It
creates the tenant namespace carrying `app`, `tenant` and
`sovereignty.liquidreply.io/tenant`, and stops. The reconciler adds the
jurisdiction, sourced from the cluster's own `plane-identity` ConfigMap rather
than from any Terraform variable.

The ordering constraint that used to live here is gone with it. Creating a
tenant namespace no longer trips the policy, because the rule's precondition
compares the old label to the new one and both are empty. So adding a tenant to
a plane that already has its policies installed now works:

```
terraform apply                    # creates the namespace, unlabelled
kubectl apply -f tenants/new.yaml  # the reconciler projects the jurisdiction
```

Updates are unaffected for a different reason: `vcluster-fleet` sets
`ignore_changes = [metadata[0].labels]`, so no patch Terraform sends ever
carries the label.

**The window between the two is fail-closed.** Between namespace creation and
projection, the namespace has a tenant label and no jurisdiction, and the
second rule of `residency-namespace-vs-plane` refuses every pod in it. Nothing
runs in a namespace whose jurisdiction this plane has not asserted. That is why
the `sovereignty.liquidreply.io/tenant` label must stay on the Terraform side:
it is what makes the gap closed rather than invisible.

**Why one writer and not two.** The earlier design had Terraform write the
label as cluster-admin, which forced the policy to exempt a second identity,
`sovereignty-bootstrap`. Two things were wrong with it, and the repo is worth
reading as a cautionary example of both:

- On a real plane that ServiceAccount had no RoleBinding and nothing
  authenticated as it. The exemption pointed at an identity that could do
  nothing -- enforcement theatre.
- In the local demo the same name **was** bound to `cluster-admin`, so the
  label became writable by every operator holding the cluster credential. That
  is precisely the hole the policy's own comment warns against. The warning and
  the hole were three files apart.

`audits/audit.sh` now reports any additional exemption -- a second
ServiceAccount, or any `clusterRoles` entry -- as a critical finding, so the
shortcut cannot come back quietly.

**What the reconciler needs for this to hold.** It watches Namespaces, not just
Tenants. Without that watch the projection is event-driven on Tenants alone and
a stripped label stays stripped until the next Tenant write or the manager's
resync. That matters more than it sounds: rule 1 of
`residency-namespace-vs-plane` has a precondition requiring a non-empty label,
so an unlabelled namespace does not fail the rule, it vanishes from it. Pods
already running keep running. See `SetupWithManager` in
`reconciler/internal/reconcile/controller.go`.

### ExternalSecret must exist before the policy does

Kyverno resolves every kind named in `match.resources.kinds` to a real GVR
before it will admit a ClusterPolicy. On a cluster with no External Secrets
installed, `residency-secretstore.yaml` is rejected outright:

```
unable to convert GVK to GVR for kinds ExternalSecret,
err: failed to find resource (*/*/ExternalSecret/)
```

Not inert -- rejected. On a real plane the data-plane module installs External
Secrets (`external_secrets_enabled`, default true). For the local demo,
`kind/crds/externalsecret-stub.yaml` registers the type and nothing else.

## What is not built yet

Stated plainly, because a reference that overclaims is worse than none:

- **`pl` plane.** The jurisdiction map and CRD enum include it; no root module
  instantiates it. v0 is two planes.
- **In-plane Git and registry mirrors, per-plane intermediate CA, ESO
  backends.** See [`DEGRADATION.md`](DEGRADATION.md) for which horizon rows
  that leaves unimplemented.
- ~~**`--from-cluster` audit mode never run.**~~ Run against the live FR plane:
  2 PASS, 1 FAIL, exit 1 -- the FAIL being `team-frontend`, the NL tenant,
  correctly reported as having no plane in this cluster. What it exposed, and
  is now fixed: its citations pointed into a temp snapshot deleted before the
  report was read -- and for a Tenant applied from stdin, at a repo path that
  never existed. Cluster-mode citations now name the live object (below).
  Once the NL plane existed, the same audit over both contexts reported 3 PASS
  and 0 critical findings.
- **Flux is installed but not pointed at anything.** The data-plane module
  installs the flux2 chart, and that is all: no `GitRepository`, no
  `Kustomization`. `git_repo_url` is accepted by the module and currently
  unused. So the pull model is argued for and its agent is present, while
  Tenant objects still arrive by `kubectl apply` (step 5 of the runbook). The
  sovereignty claim that depends on this -- that no credential for a plane
  exists outside it -- holds either way, because nothing pushes in; what is
  missing is the automation, not the boundary.
- ~~**The NL plane on Scaleway.**~~ Applied 2026-11-10, alongside FR. The
  four-denial demo and the two-context audit have run against both live
  planes; see "Verified -- On Scaleway" below.
- **The control-plane root.** `terraform validate` passes; nothing has been
  applied. ArgoCD on Scaleway is unverified.
- **Network egress.** The only network policy on a tenant namespace blocks the
  cloud metadata address and allows every other destination, so a pod can send
  data to any country. `crossBorderReads` is checked as a declaration only. The
  planes already run Cilium, so the next step is default-deny egress per tenant
  namespace, an in-jurisdiction `toFQDNs` allow-list, and Hubble flow logs as
  audit evidence.

## Verified

The local two-plane path is tested end to end on kind (Kubernetes 1.33,
Kyverno 1.13.2). All four denials fire, each from the policy it is supposed to:

| # | Scenario | Acting as | Result |
|---|---|---|---|
| 1 | FR tenant -> FR plane | `sovereignty-reconciler` | ADMITTED |
| 2 | FR tenant -> NL plane | `sovereignty-reconciler` | DENIED by `residency-namespace-vs-plane` |
| 3a | Forge the jurisdiction label | a tenant admin with real namespace-write RBAC | DENIED by `residency-label-integrity` |
| 3b | The same write, as the cluster's own admin | cluster-admin, no impersonation | DENIED by `residency-label-integrity` |
| 4 | Regulated tenant, DR in another member state | cluster-admin | DENIED by CEL in the CRD |

Two rows carry the argument. **Step 2**: the only identity allowed to write the
label is still refused when it tries to place a French tenant in the
Netherlands -- writing the label and placing a tenant are different
permissions. **Step 3b**: holding the cluster's admin credential does not make
you the reconciler. That row became possible only when the bootstrap exemption
was removed; an exclude list with two entries cannot make the claim, because
whoever holds the second entry holds the label.

The audit CLI is tested against the manifests in `--from-dir` mode, including
its negative paths (missing integrity policy, DR outside jurisdiction,
cross-border reads on a regulated tenant, and a tenant pinned to a jurisdiction
with no plane). `audits/audit_test.sh` drives cluster mode's citations and
per-plane policies from fixture snapshots: no citation in a cluster report
shaped like a file path, and each tenant judged by its own plane's policies.

### On Scaleway

Two planes have been applied for real, on 2026-11-10: `sovereignty-data-fr`
(Kapsule in `fr-par`, regulator ANSSI) and `sovereignty-data-nl` (Kapsule in
`nl-ams`, regulator Autoriteit Persoonsgegevens). Same provider, same contract,
both in the EU -- and they still refuse each other's tenants. Both were torn
down on 2026-11-25 with the teardown step above, which left no volumes behind;
the results below are from the live run.

`demo/deny-fr-to-nl.sh`, pointed at both live clusters:

| # | Scenario | Acting as | Result |
|---|---|---|---|
| 1 | FR tenant -> FR plane | `sovereignty-reconciler` | ADMITTED |
| 2 | FR tenant -> NL plane | `sovereignty-reconciler` | DENIED by `residency-namespace-vs-plane` |
| 3a | Forge the label in the NL plane | a tenant admin with real namespace-write RBAC | DENIED by `residency-label-integrity` |
| 3b | The same write, no impersonation | the kubeconfig's cluster-admin | DENIED by `residency-label-integrity` |
| 4 | Regulated tenant, DR in another member state | cluster-admin | DENIED by CEL in the CRD |

The refusal in step 2, from Kyverno in Amsterdam:

```
RESIDENCY DENIED: namespace jurisdiction 'fr' does not match plane
jurisdiction 'nl' (region nl-ams, regulator Autoriteit Persoonsgegevens).
Both may be in the EU. "EU-compliant" is not an answer to "which
jurisdiction?".
```

`./audits/audit.sh --from-cluster --context admin@sovereignty-data-fr --context
admin@sovereignty-data-nl`: **3 tenants, 3 PASS, 0 FAIL, 0 critical findings**,
both planes enumerated with their regions and regulators. An hour earlier, with
only the FR plane up, the same command reported `team-frontend` as **FAIL /
`NO_PLANE_IN_JURISDICTION`** -- pinned to `nl`, with no plane declaring that
jurisdiction. It flipped to PASS when the NL plane came up. The report changed
because the infrastructure changed, not because anyone edited it.

What the FR plane established on its own, before NL existed: Kapsule in
`fr-par`, two tenants, the reconciler pulling from a registry in the same
region.

| Behaviour | Evidence |
|---|---|
| The jurisdiction is where the hardware is | `cluster_id = "fr-par/28a2de71-…"`, `region = "fr-par"`, `regulator = "ANSSI"` — the region is in the cluster's own ID |
| Kubernetes version resolves under auto-upgrade | asked for `1.36`, Scaleway runs `1.36.5` |
| The image is pulled from inside the jurisdiction | `rg.fr-par.scw.cloud/sovereignty-data-fr-registry`, `linux/amd64` |
| Kyverno accepts the policies | all four ClusterPolicies created on 1.13.2 |
| The agent projects on real hardware | `projected jurisdiction … jurisdiction=fr` for both FR tenants |
| Terraform does not fight the agent | with the policies installed, `terraform plan` leaves the tenant namespaces alone |

Five things were wrong, and every one of them was invisible locally:

- **`k8s_version = "1.32"` no longer exists.** Kapsule keeps the last three
  minors. `infra/preflight.sh` asks the API before anything is created; it is
  what caught this.
- **The image was built for the wrong architecture.** A native build on an
  arm64 laptop runs perfectly in kind -- whose nodes are containers on that
  same laptop -- and dies on an amd64 Kapsule node with `exec format error`.
  The Dockerfile cross-compiles now.
- **Kyverno chart `3.2.6` ships Kyverno 1.12**, which rejects every policy here
  (`unknown field "spec.rules[0].validate.failureAction"`, a 1.13 feature).
  kind pinned a release version, Terraform pinned a chart version, and a chart
  version does not reveal what it ships.
  `hack/check-kyverno-version.sh` now resolves one against the other.
- **The planes locked different Scaleway providers**: FR on 2.88.0, NL and
  the control plane on 2.83.0. `~> 2.66` permitted any 2.x, each root locked
  whatever was current at its last `init`, and the lock files were gitignored
  -- so two planes meant to differ by one variable were built by different
  provider code while their HCL read identical. The locks are committed now,
  and `hack/check-provider-locks.sh` (in `make test` and CI) fails when any
  two roots lock a provider at different versions.
- **Terraform and the reconciler both wrote the jurisdiction label**, Terraform
  as cluster-admin -- the identity `residency-label-integrity` exists to
  refuse. The plan wanted `managed-by: sovereignty-reconciler -> terraform`
  on every apply, an oscillation with no fixed point. Terraform no longer
  writes the label at all; there is now exactly one writer and the policy has
  no exemption list to join. See "Running Terraform against a plane with
  policies installed".

The reconciler has run in both kind planes (`make kind-up-full`). What the live
run established, beyond what unit tests can reach:

| Behaviour | Evidence from the FR plane |
|---|---|
| Plane identity is read, not assumed | `plane identity established jurisdiction=fr region=fr-par regulator=ANSSI` |
| Leader election works with the shipped RBAC | `Successfully acquired lease sovereignty-system/sovereignty-reconciler.liquidreply.io` |
| Both FR tenants projected | `team-data-platform` and `team-research` at `Projected=fr` |
| The NL tenant was declined, not mislabelled | `team-frontend` got no namespace and no label on the FR plane, and reads `NotThisJurisdiction` |
| Namespaces carry the plane's label, written by the agent | `vcluster-team-*` labelled `jurisdiction=fr`, `managed-by=sovereignty-reconciler` -- the `managed-by` value is the agent's, so the label on a live plane was demonstrably projected rather than stamped by Terraform |
| The namespace is adopted, not recreated | the `vcluster-team-*` namespaces predate the agent by hours and keep their original creation time; no duplicate was made |

The readiness gate that brings a plane up is itself unit-tested, with no
cluster, by `make kind-lib-test`: an absent `readyReplicas` (the API server
omits the field at zero), a Deployment scaled to zero, an empty namespace, and
an unreadable cluster, which must fail closed rather than read as "nothing is
unready here".

It reports more than `kubectl wait --for=condition=Available`, which prints
"timed out waiting for the condition" whether the workload is unready or the
watch delivered nothing. It names the Deployments still pending instead.

The trap it exists to survive: `kubectl get pods` shows `READY 1/1` off
container readiness, while a Deployment's `readyReplicas` counts pods whose
PodReady *condition* is true. A node that flaps leaves four pods reading
"1/1 Running, 0 restarts" whose Deployments have zero ready replicas -- a plane
with no admission control that looks perfectly healthy. The gate believes the
Deployment, and on failure prints the PodReady condition next to container
readiness so the difference is visible.

The *create* branch of `ensureNamespace` was exercised on the FR plane later
the same day: a Tenant applied from stdin, absent from Terraform's `tenants`
map, made the reconciler create `vcluster-team-probe` carrying both the
jurisdiction and the tenant label -- so a reconciler-created namespace is
covered by the fail-closed rule exactly as a Terraform-created one is. One path
is still unexercised in a cluster, and the table deliberately does not claim
it: the plane-identity ConfigMap watch, which only fires when someone corrects
a plane's jurisdiction. It is covered by unit tests only.

The Scaleway run also found the one bug the local demo could not: the agent
reported Ready while its Tenant informer was failing. controller-runtime serves
the probe endpoints before starting caches, so `healthz.Ping` as a readiness
check is true from process start. The CRD had not been applied yet, so the agent
restarted twice while the pod read `1/1 Running` and Terraform's
`wait_for_rollout` called the apply a success. Readiness now gates on informer
sync, and the CRD is applied before the agent is deployed.

That run also showed `team-frontend` with an entirely empty status, which cannot
distinguish "this plane considered the tenant and declined it" from "the agent
never saw it" -- the first question an auditor asks about a tenant belonging to
another member state. The skip path now records a `NotThisJurisdiction`
condition, so `kubectl get tenants` says which -- confirmed in the FR plane,
where `team-frontend` reports it while the two FR tenants report `Projected`.

That run also found a bug no offline test could: every condition's
`observedGeneration` was being discarded, because the CRD's abbreviated
condition schema did not declare the field and **a CRD prunes undeclared fields
silently** -- the status write succeeded and the field simply vanished. The only
evidence was a client-go warning in the agent's log. The schema is now the full
`metav1.Condition` one, and a unit test reads the reason pattern out of the CRD
so the agent and the schema cannot drift apart.

## Open questions

- **Is `tenancyTier` in the right object?** It is vcluster sizing, not
  sovereignty, and modelling it here drifts toward competing with Capsule and
  vCluster Platform rather than composing with them. A jurisdiction-only CRD
  with a `tenantRef` into an existing tenancy engine may be the better shape.
  Kept for now because it matches the existing Terraform fleet.
- **Storage classes share names across jurisdictions.** Scaleway uses the same
  class names in every region, so a class is in-jurisdiction because it is
  scoped to *this* cluster. The allow-list earns its keep against classes added
  later that point at a remote backend. It currently names `scw-bssd`, a legacy
  alias; Kapsule's default is now `sbs-default` (`multi-tenant-b74`).
- **The CRD group** `sovereignty.liquidreply.io` is a placeholder. Change it,
  and `label_prefix` with it.

## Requirements

`yq` (mikefarah v4), `jq`, `terraform` >= 1.5, and for the local demo `kind`
and `kubectl`. Kyverno >= 1.13 — the policies use per-rule
`validate.failureAction`. For the reconciler, Go >= 1.26 and Docker: `go.mod`
requires 1.26, and `reconciler/hack/check-go-version.sh` holds the Dockerfile
base image to it.

## Legal note

This repository demonstrates an engineering pattern. It is not legal advice,
and it does not claim any qualification: notably, **the demo does not run on a
SecNumCloud-qualified platform.**
