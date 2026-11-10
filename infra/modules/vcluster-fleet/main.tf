# One isolated virtual cluster per tenant, inside one jurisdiction.
#
# This is the scaleway-vcluster fleet, refactored into a module and given the
# one thing it was missing: every namespace is now stamped with the plane's
# jurisdiction. That label is the left-hand side of every residency comparison
# Kyverno makes, and policies/residency-label-integrity.yaml is what stops a
# tenant rewriting it.

# TERRAFORM DOES NOT WRITE THE JURISDICTION LABEL. It used to, and that was the
# one place this repo contradicted its own argument.
#
# The label is the left-hand side of every residency comparison Kyverno makes,
# and residency-label-integrity exists to ensure exactly one writer. Terraform
# wrote it too, as cluster-admin, which forced the policy to carry an exemption
# for a bootstrap identity -- and an exemption is the thing an attacker aims at.
# Terraform also sourced the value from var.jurisdiction, a variable any pull
# request can change, while the reconciler sources it from the plane's own
# identity. Two writers, two sources of truth, one of them reachable by whoever
# can edit this file.
#
# So this module creates the namespace and stops there. The reconciler stamps
# the jurisdiction, from the cluster it is standing in. Three consequences, all
# of them wanted:
#
#   1. Creating a tenant namespace no longer trips the integrity policy. The
#      policy's precondition compares the old label to the new one, and both
#      are empty here, so the rule does not fire. Adding a tenant to a plane
#      that already has its policies installed now works; it used to be refused.
#   2. The window between create and projection is fail-CLOSED, not fail-open.
#      The /tenant label below is what residency-namespace-vs-plane's second
#      rule selects on, so every pod in an unlabelled tenant namespace is
#      denied until the reconciler has asserted this plane's jurisdiction over
#      it. Keep that label.
#   3. The policy needs no bootstrap exemption at all, so it no longer has one.
#
# What this depends on: the reconciler WATCHES namespaces (see
# SetupWithManager). Without that watch the label would not arrive until some
# unrelated Tenant event, and these namespaces would sit unusable.
resource "kubernetes_namespace" "vcluster" {
  for_each = var.vclusters

  metadata {
    name = "vcluster-${each.key}"
    labels = {
      "app"    = "vcluster"
      "tenant" = each.key

      # Selected by residency-namespace-vs-plane's second rule, which denies
      # pods whose namespace carries this label without a matching
      # jurisdiction. This is what makes the pre-projection window closed.
      "${var.label_prefix}/tenant" = each.key

      "terraform" = "true"
    }
  }

  lifecycle {
    # Losing this label silently would disable residency enforcement for the
    # namespace without anything appearing to break. Refuse to destroy it.
    prevent_destroy = true

    # The reconciler ADDS labels this module does not set -- the jurisdiction
    # and its own managed-by. Without this, every plan would want to remove
    # them again: an oscillation with no fixed point, one apply apart forever.
    # That was observed on the FR plane before Terraform stopped writing the
    # jurisdiction itself, and it would still happen now, because Terraform
    # reads a namespace with more labels than it declared.
    #
    # It is also what keeps the UPDATE path from being denied: a patch that
    # carried <prefix>/jurisdiction would be refused for this provider, which
    # authenticates as cluster-admin. Ignoring the labels keeps that key out of
    # the patch Terraform sends.
    #
    # The whole map, not individual keys: ignore_changes takes only constant
    # keys, and "${var.label_prefix}/jurisdiction" is an expression ("A single
    # static variable reference is required"). Hardcoding the default prefix
    # here would add another place that has to change in step with
    # label_prefix and the policies' JMESPath, and the one that silently
    # stopped working would be this one.
    #
    # The cost: if someone strips the "tenant" label by hand, Terraform will
    # not put it back. The reconciler will -- it watches namespaces, so a
    # stripped sovereignty label is restored within a reconcile -- and until
    # then residency-namespace-vs-plane refuses pods in that namespace.
    #
    # Annotations for the same reason, found the first time the demo ran
    # against a real plane. demo/deny-fr-to-nl.sh step 1 applies this namespace
    # with kubectl, which warns
    #
    #   resource namespaces/vcluster-team-data-platform is missing the
    #   kubectl.kubernetes.io/last-applied-configuration annotation
    #
    # and then adds it. Terraform did not declare that annotation, so the next
    # plan wanted to remove it -- the repo's own demo putting the repo's own
    # plane into drift. It never showed up locally: on kind these namespaces are
    # created by kubectl, so there is no Terraform resource to drift.
    ignore_changes = [metadata[0].labels, metadata[0].annotations]
  }
}

resource "helm_release" "vcluster" {
  for_each = var.vclusters

  name       = each.key
  namespace  = kubernetes_namespace.vcluster[each.key].metadata[0].name
  repository = "https://charts.loft.sh"
  chart      = "vcluster"
  version    = var.vcluster_chart_version

  wait          = true
  wait_for_jobs = true
  timeout       = 600

  values = [
    yamlencode({
      controlPlane = {
        distro = {
          k3s = {
            extraArgs = ["--service-cidr=${var.service_cidr}"]
          }
        }
        statefulSet = {
          resources = {
            limits = {
              cpu    = each.value.cpu_limit
              memory = each.value.memory_limit
            }
            requests = {
              cpu    = "100m"
              memory = "128Mi"
            }
          }
          persistence = {
            volumeClaim = {
              enabled      = "auto"
              size         = each.value.storage_size
              storageClass = each.value.storage_class
              accessModes  = ["ReadWriteOnce"]
            }
          }
        }
      }
      sync = {
        fromHost = {
          nodes = {
            enabled  = true
            selector = { all = true }
          }
        }
      }
    })
  ]

  depends_on = [kubernetes_namespace.vcluster]
}

resource "kubernetes_resource_quota" "vcluster" {
  for_each = { for k, v in var.vclusters : k => v if v.isolation_enabled }

  metadata {
    name      = "vcluster-quota"
    namespace = kubernetes_namespace.vcluster[each.key].metadata[0].name
  }

  spec {
    hard = {
      "requests.cpu"    = each.value.resource_quota_cpu
      "requests.memory" = each.value.resource_quota_memory
      "limits.cpu"      = each.value.resource_quota_cpu_limit
      "limits.memory"   = each.value.resource_quota_memory_limit
    }
  }
}

# Blocks the cloud metadata service, which would otherwise hand a tenant the
# node's identity. Unchanged from the original fleet.
resource "kubernetes_network_policy" "vcluster_isolation" {
  for_each = { for k, v in var.vclusters : k => v if v.isolation_enabled }

  metadata {
    name      = "deny-metadata-access"
    namespace = kubernetes_namespace.vcluster[each.key].metadata[0].name
  }

  spec {
    pod_selector {}

    egress {
      to {
        ip_block {
          cidr   = "0.0.0.0/0"
          except = ["169.254.169.254/32"]
        }
      }
    }

    policy_types = ["Egress"]
  }
}
