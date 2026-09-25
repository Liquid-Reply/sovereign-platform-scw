# Degradation horizon

"Vendor-disappearance-safe" is a binary claim, and it does not survive
contact with a reviewer. The honest version is a **horizon**: not *whether*
you survive losing the control plane, but *how long each component keeps
working, and what kills it*.

Assume the control plane is gone at **T+0**. It does not come back.

| Component | Still works? | Dies when | What buys the horizon |
|---|---|---|---|
| Running workloads | Yes | Never | Each data plane is a real cluster, not a scheduling shim |
| New deploys / reconciliation | No | T+0 | In-plane Git mirror of the manifests |
| **Image pulls on node replacement** | **Yes, until a node is replaced** | **First node churn** | **In-plane registry mirror (Zot or Harbor)** |
| Workload TLS | Yes | Cert lifetime (cert-manager default 90d) | Per-plane intermediate CA, issued in-plane |
| Secret refresh | Yes | ESO `refreshInterval` | Per-jurisdiction ESO backend inside the boundary |
| Telemetry | Yes | Never | Observability runs in-plane; nothing crosses the boundary |
| Cross-plane aggregation / portal | No | T+0 | Accepted loss. It is a convenience layer |

## The row that matters

**Image pulls.** Everything on this list looks survivable until a node is
replaced and nothing can start. The cluster is healthy, the control plane is
irrelevant to a running pod, and then the autoscaler replaces one node at 3am
and that node cannot pull a single image.

Nobody writes this row down. It is the difference between a survival claim
that holds and one that evaporates the first time hardware fails.

It is also the reason `autohealing` and `autoscaling` are not unambiguously
good in a sovereignty context: both *cause node churn*, which is precisely the
event that converts a latent dependency into an outage. You either mirror
images in-plane, or you accept that your horizon is "until the next node
replacement" and say so.

## What v0 actually implements

Be precise about this, because the table above describes the design and v0 is
not the whole design:

| Row | v0 status |
|---|---|
| Running workloads survive | **Implemented.** Real Kapsule clusters per jurisdiction |
| Telemetry stays in-plane | **Implemented.** `kube-prometheus-stack` per plane, `remoteWrite: []` |
| Cross-plane aggregation is absent | **Implemented**, by not building it |
| In-plane Git mirror | Not built |
| In-plane registry mirror | Not built |
| Per-plane intermediate CA | Not built. cert-manager is installed on the control plane only |
| Per-jurisdiction ESO backend | Allow-list is enforced; the backends are not provisioned |

So v0's honest horizon is: **workloads run indefinitely, telemetry keeps
working, and everything else degrades at T+0 or at first node churn.** That is
still a better answer than most platforms can give, and it is a real answer
rather than a marketing one.

## How an auditor should read this

The useful question is not "are you vendor-independent". It is:

> Name the component. Tell me how long it works without your vendor, and what
> event ends that.

Every row above answers that in one line. That is the artifact.
