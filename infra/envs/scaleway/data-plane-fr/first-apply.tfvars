# Values for the FIRST apply of the FR plane, passed explicitly:
#
#   terraform apply -var-file=first-apply.tfvars
#
# Not named *.auto.tfvars on purpose. An auto-loaded file would keep telemetry
# switched off for every later apply without anyone noticing, and "is telemetry
# running inside this plane" is a question this repo claims to answer.
#
# Drop the -var-file on the apply that turns observability on.

# Kyverno alone is four deployments; the reconciler, External Secrets and Flux
# follow. Adding kube-prometheus-stack on top of two DEV1-M nodes (3 vCPU,
# 4 GB each) risks pods stuck Pending, which reads like a Terraform failure and
# is not one. Bring the plane up first, then add telemetry as its own apply so
# that a failure there is unambiguous.
observability_enabled = false

# Confirm these two against ./infra/preflight.sh before applying -- Kapsule
# carries only the last three Kubernetes minors, and node-type availability is
# per zone.
k8s_version = "1.36"
node_type   = "DEV1-M"
node_count  = 2

# Flux has nothing to pull until the repo has a remote. Left empty so the plane
# comes up without it; the reconciler reads Tenant objects applied by hand in
# step 5 of the runbook either way.
git_repo_url = ""

# node_count is where the pool STARTS; the autoscaler decides where it goes.
# It took this pool from 2 to 3 within two minutes of creation, on a cluster
# with nothing but system workloads on it. The ceiling is what bounds the bill,
# and the module default is 10 DEV1-M -- more than a demo should be able to
# reach by accident.
min_nodes = 1
max_nodes = 4

# This plane is built to be torn down, so let Scaleway reclaim the volumes the
# CSI driver provisioned for it. The module default is false, which is correct
# for a plane holding tenant data and wrong here: the first FR teardown left two
# 5 GiB vcluster PVCs detached and billing, identified by nothing but a deleted
# cluster's UUID. Check for strays after a destroy either way --
#
#   scw block volume list zone=fr-par-1
#
# anything with status "available" and no references is attached to nothing.
delete_additional_resources = true
