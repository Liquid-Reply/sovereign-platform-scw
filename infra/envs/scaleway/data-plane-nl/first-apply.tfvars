# Values for the FIRST apply of the NL plane, passed explicitly:
#
#   terraform apply -var-file=first-apply.tfvars
#
# Not named *.auto.tfvars on purpose. An auto-loaded file would keep telemetry
# switched off for every later apply without anyone noticing, and "is telemetry
# running inside this plane" is a question this repo claims to answer.
#
# Drop the -var-file on the apply that turns observability on.

# Kyverno alone is four deployments; the reconciler, External Secrets and Flux
# follow. Adding kube-prometheus-stack on top of two small nodes risks pods
# stuck Pending, which reads like a Terraform failure and is not one. Bring the
# plane up first, then add telemetry as its own apply so that a failure there
# is unambiguous.
observability_enabled = false

# CONFIRM BOTH AGAINST ./infra/preflight.sh nl BEFORE APPLYING, and expect the
# node type to need changing rather than the version.
#
# Kubernetes minors are regional, and the FR plane came up on 1.36 (now running
# 1.36.5 after one auto-upgrade window). nl-ams usually offers the same set.
#
# NODE TYPE IS THE ONE TO WATCH. The legacy DEV1 range is not offered in every
# zone, so DEV1-M working in fr-par-1 says nothing about nl-ams-1; preflight
# checks it per zone and prints what is available there if it is not. A pool
# that cannot allocate leaves the cluster in "pool_required" and the apply
# hanging, which looks nothing like "that instance type does not exist here".
k8s_version = "1.36"
node_type   = "DEV1-M"
node_count  = 2

# Flux has nothing to pull until the repo has a remote. Left empty so the plane
# comes up without it; the reconciler reads Tenant objects applied by hand
# either way.
git_repo_url = ""

# node_count is where the pool STARTS; the autoscaler decides where it goes.
# On the FR plane it went 2 -> 3 within two minutes of creation with nothing but
# system workloads scheduled, then back down to 1 once it had been idle. The
# ceiling is what bounds the bill.
min_nodes = 1
max_nodes = 4

# This plane is built to be torn down, so let Scaleway reclaim the volumes the
# CSI driver provisioned for it. The module default is false, which is correct
# for a plane holding tenant data and wrong here.
#
# This is not a hypothetical. On 2026-11-10 this account held 43 detached
# volumes totalling 569 GiB, orphaned by eleven clusters that no longer
# existed, costing roughly EUR 46/month and identifiable only by the dead
# cluster's UUID in the volume name. Check for strays after a destroy either
# way --
#
#   scw block volume list zone=nl-ams-1
#
# -- and before deleting anything, confirm the owning cluster is really gone.
# A volume reads "available" whenever no node has it attached, which includes a
# Bound PVC whose pod is not currently scheduled: on this same account five
# such volumes belonged to live Langfuse and vLLM workloads.
delete_additional_resources = true
