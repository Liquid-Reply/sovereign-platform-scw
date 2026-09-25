# One isolated virtual cluster per tenant, inside one jurisdiction.
#
# This is the scaleway-vcluster fleet, refactored into a module and given the
# one thing it was missing: every namespace is now stamped with the plane's
# jurisdiction. That label is the left-hand side of every residency comparison
# Kyverno makes, and policies/residency-label-integrity.yaml is what stops a
# tenant rewriting it.

locals {
  # Terraform bootstraps these namespaces before the reconciler exists. In
  # steady state the reconciler owns this label; here we set the same value
  # from the same source of truth, so the two cannot disagree.
  sovereignty_labels = {
    "${var.label_prefix}/jurisdiction" = var.jurisdiction
    "${var.label_prefix}/managed-by"   = "terraform"
  }
}

resource "kubernetes_namespace" "vcluster" {
  for_each = var.vclusters

  metadata {
    name = "vcluster-${each.key}"
    labels = merge(local.sovereignty_labels, {
      "app"                        = "vcluster"
      "tenant"                     = each.key
      "${var.label_prefix}/tenant" = each.key
      "terraform"                  = "true"
    })
  }

  lifecycle {
    # Losing this label silently would disable residency enforcement for the
    # namespace without anything appearing to break. Refuse to destroy it.
    prevent_destroy = true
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
