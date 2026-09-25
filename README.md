# sovereign-platform-scw

A runnable reference for **jurisdiction as a first-class, member-state-granular
field on a tenant** — reconciled into namespace labels, storage allow-lists,
secret backends and telemetry routing, refused at admission, and provable by a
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
make kind-up   # two planes: sov-fr, sov-nl
make demo      # the fr -> nl denial
make kind-down
```

## Layout

```
crds/tenant.yaml          the primitive: jurisdiction as a member state
tenants/                  three tenants covering the matrix
tenants/invalid/          a tenant that exists to be rejected
planes/<j>/               each plane's statement of its own jurisdiction
policies/                 four Kyverno policies; all four are load-bearing
audits/                   the audit CLI -- built first, on purpose
demo/                     the fr -> nl denial
kind/                     local two-plane substrate
infra/modules/            kapsule-cluster, vcluster-fleet, data-plane, control-plane
infra/envs/scaleway/      one root module per plane
DEGRADATION.md            per-component survival horizon
```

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

## Terraform

```bash
cd infra/envs/scaleway/data-plane-fr
export TF_VAR_project_id=...   # never commit this
terraform apply -target=module.data_plane.module.cluster   # first run only
terraform apply
```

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
| Helm: Kyverno, ArgoCD, cert-manager, kube-prometheus-stack | `policies/*.yaml` |
| `plane-identity` ConfigMap (derived from the region) | `tenants/*.yaml` |
| Tenant namespaces, quotas, network policies | |

The split is deliberate: Terraform owns anything that needs a cloud API or
must be derived from the real region; custom resources are GitOps'd, because
`kubernetes_manifest` requires the CRD to exist at plan time.

## What is not built yet

Stated plainly, because a reference that overclaims is worse than none:

- **The reconciler.** `Tenant.spec.jurisdiction` is not yet watched by a
  controller. Terraform stamps the same label from the same source of truth,
  and the ServiceAccount the integrity policy names already exists, so the
  seam is real — but the projection is bootstrap-time, not continuous.
- **`pl` plane.** The jurisdiction map and CRD enum include it; no root module
  instantiates it. v0 is two planes.
- **In-plane Git and registry mirrors, per-plane intermediate CA, ESO
  backends.** See [`DEGRADATION.md`](DEGRADATION.md) for which horizon rows
  that leaves unimplemented.
- **`--from-cluster` audit mode.** Written, never executed against a live
  cluster. `--from-dir` is tested.

## Open questions

- **Is `tenancyTier` in the right object?** It is vcluster sizing, not
  sovereignty, and modelling it here drifts toward competing with Capsule and
  vCluster Platform rather than composing with them. A jurisdiction-only CRD
  with a `tenantRef` into an existing tenancy engine may be the better shape.
  Kept for now because it matches the existing Terraform fleet.
- **Storage classes are not unique per jurisdiction.** Scaleway names its
  default `scw-bssd` in every region; the class is in-jurisdiction because it
  is scoped to *this* cluster, not because of its name. The allow-list earns
  its keep against classes added later that point at a remote backend.
- **The CRD group** `sovereignty.liquidreply.io` is a placeholder. Change it,
  and `label_prefix` with it.

## Requirements

`yq` (mikefarah v4), `jq`, `terraform` >= 1.5, and for the local demo `kind`
and `kubectl`. Kyverno >= 1.12 — the policies use per-rule
`validate.failureAction`.

## Legal note

This repository demonstrates an engineering pattern. It is not legal advice,
and it does not claim any qualification: notably, **the demo does not run on a
SecNumCloud-qualified platform.**
