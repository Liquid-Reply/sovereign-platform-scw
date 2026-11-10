# One data plane = one jurisdiction.
#
# The whole point of this module is the locals block below: region, regulator
# and identity are all DERIVED from var.jurisdiction. There is no way to stand
# up a cluster in nl-ams and label it 'fr' without editing this map in a pull
# request, which is exactly the review step the design is trying to create.

locals {
  # Member state -> where it physically is, and who regulates it.
  jurisdiction_map = {
    fr = { region = "fr-par", zone = "fr-par-1", regulator = "ANSSI" }
    nl = { region = "nl-ams", zone = "nl-ams-1", regulator = "Autoriteit Persoonsgegevens" }
    pl = { region = "pl-waw", zone = "pl-waw-1", regulator = "UODO" }
  }

  here = local.jurisdiction_map[var.jurisdiction]
}

module "cluster" {
  source = "../kapsule-cluster"

  cluster_name = var.cluster_name
  region       = local.here.region
  zone         = local.here.zone
  k8s_version  = var.k8s_version
  cni          = var.cni
  node_type    = var.node_type
  node_count   = var.node_count
  min_nodes    = var.min_nodes
  max_nodes    = var.max_nodes
  tags         = concat(["sovereignty", "jurisdiction-${var.jurisdiction}"], var.tags)

  delete_additional_resources = var.delete_additional_resources
}

# This plane's own registry, in this plane's region.
#
# Nothing forces the reconciler to be pulled from here -- var.reconciler_image
# decides that, and the operator sets it. What this gives them is somewhere
# in-jurisdiction to push to, so the choice is available at all. The endpoint is
# an output; see the README runbook for the push step, which has to happen
# between the two applies because the Deployment cannot pull an image that has
# not been pushed yet.
resource "scaleway_registry_namespace" "plane" {
  count = var.create_registry ? 1 : 0

  name        = var.registry_name != "" ? var.registry_name : "${var.cluster_name}-registry"
  region      = local.here.region
  description = "Images for the ${var.jurisdiction} plane. Regional on purpose: see DEGRADATION.md."
  is_public   = false
}

# THE RIGHT-HAND SIDE OF EVERY RESIDENCY COMPARISON.
#
# Kyverno reads this ConfigMap and compares it to the namespace label. It is
# written from local.here, which is written from var.jurisdiction, which is
# also what chose the region the cluster was built in. One source, one truth.
resource "kubernetes_config_map" "plane_identity" {
  metadata {
    name      = "plane-identity"
    namespace = "kube-system"
    labels = {
      "${var.label_prefix}/component" = "plane-identity"
    }
  }

  data = {
    jurisdiction          = var.jurisdiction
    region                = local.here.region
    regulator             = local.here.regulator
    allowedStorageClasses = join(",", var.allowed_storage_classes)
    allowedSecretStores   = join(",", coalescelist(var.allowed_secret_stores, ["eso-${var.jurisdiction}"]))
  }

  depends_on = [module.cluster]
}

resource "helm_release" "kyverno" {
  name             = "kyverno"
  namespace        = "kyverno"
  create_namespace = true
  repository       = "https://kyverno.github.io/kyverno"
  chart            = "kyverno"
  version          = var.kyverno_chart_version

  wait    = true
  timeout = 600

  values = [
    yamlencode({
      # Disable the post-upgrade policy-report cleanup hook.
      #
      # Not a preference: the hook cannot run. It pulls
      # docker.io/bitnami/kubectl:1.30.2, and Bitnami withdrew their public
      # Docker Hub catalog in 2025 -- the tag is gone ("no such manifest"),
      # only bitnamilegacy/ still carries it. The Job's pod therefore never
      # starts, and the upgrade fails with
      #
      #   post-upgrade hooks failed: timed out waiting for the condition
      #
      # after sitting on the 600s timeout above. Observed upgrading the FR
      # plane from chart 3.2.6 to 3.3.4.
      #
      # What it does is delete policy reports left by a pre-1.13 install, so on
      # a plane built from this repo there is nothing for it to clean.
      #
      # Worth noticing what it was: an upgrade path that reaches into Docker
      # Hub. A plane whose Kyverno cannot be upgraded without a US-operated
      # registry has a cross-border dependency in its control path, which is
      # the same argument DEGRADATION.md makes about image pulls -- and here it
      # did not merely degrade, it broke outright because someone else changed
      # their distribution terms.
      policyReportsCleanup = {
        enabled = false
      }
    })
  ]

  depends_on = [module.cluster]
}

module "fleet" {
  source = "../vcluster-fleet"

  jurisdiction     = var.jurisdiction
  label_prefix     = var.label_prefix
  vclusters        = var.tenants
  depends_on_ready = module.cluster.ready

  depends_on = [
    module.cluster,
    helm_release.kyverno,
    kubernetes_config_map.plane_identity,
  ]
}

# In-plane observability. Nothing here is configured to remote-write anywhere:
# that absence is the sovereignty property, and prove-no-telemetry-leak.sh is
# what checks it stays absent.
resource "helm_release" "observability" {
  count = var.observability_enabled ? 1 : 0

  name             = "kube-prometheus-stack"
  namespace        = "observability"
  create_namespace = true
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = var.kube_prometheus_stack_version

  wait    = true
  timeout = 900

  values = [
    yamlencode({
      prometheus = {
        prometheusSpec = {
          # Intentionally empty. A remoteWrite target outside this plane would
          # export tenant telemetry across a jurisdiction boundary.
          remoteWrite = []
          externalLabels = {
            jurisdiction = var.jurisdiction
            region       = local.here.region
          }
        }
      }
      grafana = { enabled = true }
    })
  ]

  depends_on = [module.cluster]
}

# External Secrets. Two reasons it is not optional in practice:
#   1. residency-secretstore.yaml cannot be admitted without the CRD.
#   2. the whole point is a per-jurisdiction secret backend inside the boundary.
# The SecretStore itself is not created here -- it needs a real backend and
# credentials. The allow-list is enforced regardless.
resource "helm_release" "external_secrets" {
  count = var.external_secrets_enabled ? 1 : 0

  name             = "external-secrets"
  namespace        = "external-secrets"
  create_namespace = true
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = var.external_secrets_chart_version

  set {
    name  = "installCRDs"
    value = "true"
  }

  wait    = true
  timeout = 600

  depends_on = [module.cluster]
}

# Home of the reconciler and its RBAC. Nothing else lives here.
resource "kubernetes_namespace" "sovereignty_system" {
  metadata {
    name = "sovereignty-system"
    labels = {
      "app.kubernetes.io/part-of" = "sovereignty"
    }
  }

  depends_on = [module.cluster]
}

# THERE IS NO BOOTSTRAP SERVICE ACCOUNT, AND THAT IS DELIBERATE.
#
# A "sovereignty-bootstrap" account used to live here, so that Terraform could
# be the second identity allowed to write the jurisdiction label. It was never
# given a RoleBinding and nothing ever authenticated as it, so on a real plane
# the policy's exemption pointed at an identity that could do nothing -- while
# in the kind demo the same name WAS bound to cluster-admin, which voided the
# policy exactly as its own comment warns.
#
# Terraform now creates tenant namespaces without the jurisdiction label and
# the reconciler projects it from this cluster's identity, so no second writer
# is needed. If a future change seems to need one, the fix is to stop writing
# the label, not to add a name to the exclude list: audits/audit.sh reports any
# extra exemption as a critical finding.

# Flux: the plane pulls its own desired state. Nothing dials in.
#
# This is why the control plane needs no kubeconfig for this cluster, and why
# losing the control plane does not stop this plane reconciling (it only stops
# new commits being authored). See DEGRADATION.md.
resource "helm_release" "flux" {
  count = var.flux_enabled ? 1 : 0

  name             = "flux2"
  namespace        = "flux-system"
  create_namespace = true
  repository       = "https://fluxcd-community.github.io/helm-charts"
  chart            = "flux2"
  version          = var.flux_chart_version

  wait    = true
  timeout = 600

  depends_on = [module.cluster]
}

# The in-plane reconciler. Deployed by Terraform rather than by Flux so that
# the identity permitted to write jurisdiction labels exists before any Tenant
# arrives, and so a broken git state cannot remove it.
resource "kubernetes_deployment" "reconciler" {
  count = var.reconciler_enabled ? 1 : 0

  metadata {
    name      = "sovereignty-reconciler"
    namespace = kubernetes_namespace.sovereignty_system.metadata[0].name
    labels = {
      "app.kubernetes.io/name"    = "sovereignty-reconciler"
      "app.kubernetes.io/part-of" = "sovereignty"
    }
  }

  spec {
    replicas = 1

    selector {
      match_labels = {
        "app.kubernetes.io/name" = "sovereignty-reconciler"
      }
    }

    template {
      metadata {
        labels = {
          "app.kubernetes.io/name" = "sovereignty-reconciler"
        }
      }

      spec {
        service_account_name = kubernetes_service_account.reconciler.metadata[0].name

        security_context {
          run_as_non_root = true
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "manager"
          image = var.reconciler_image

          args = [
            "--leader-elect",
            "--known-jurisdictions=${join(",", keys(local.jurisdiction_map))}",
          ]

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            capabilities {
              drop = ["ALL"]
            }
          }

          liveness_probe {
            http_get {
              path = "/healthz"
              port = 8081
            }
            initial_delay_seconds = 15
            period_seconds        = 20
          }

          readiness_probe {
            http_get {
              path = "/readyz"
              port = 8081
            }
            initial_delay_seconds = 5
            period_seconds        = 10
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "64Mi"
            }
            limits = {
              cpu    = "200m"
              memory = "128Mi"
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_config_map.plane_identity]
}

# The reconciler's identity. residency-label-integrity.yaml names this
# ServiceAccount as the ONLY one permitted to write a jurisdiction label -- its
# exclude list has exactly one entry, and the audit reports a second as critical.
resource "kubernetes_service_account" "reconciler" {
  metadata {
    name      = "sovereignty-reconciler"
    namespace = kubernetes_namespace.sovereignty_system.metadata[0].name
  }
}

resource "kubernetes_cluster_role" "reconciler" {
  metadata {
    name = "sovereignty-reconciler"
  }

  rule {
    api_groups = ["sovereignty.liquidreply.io"]
    resources  = ["tenants"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    api_groups = ["sovereignty.liquidreply.io"]
    resources  = ["tenants/status"]
    verbs      = ["get", "update", "patch"]
  }

  # No delete. Removing a tenant namespace is a deliberate human action, never
  # a consequence of a Tenant object vanishing from git.
  rule {
    api_groups = [""]
    resources  = ["namespaces"]
    verbs      = ["get", "list", "watch", "create", "patch", "update"]
  }

  rule {
    api_groups = [""]
    resources  = ["configmaps"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    api_groups = ["coordination.k8s.io"]
    resources  = ["leases"]
    verbs      = ["get", "list", "watch", "create", "update", "patch"]
  }

  rule {
    api_groups = [""]
    resources  = ["events"]
    verbs      = ["create", "patch"]
  }
}

resource "kubernetes_cluster_role_binding" "reconciler" {
  metadata {
    name = "sovereignty-reconciler"
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role.reconciler.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account.reconciler.metadata[0].name
    namespace = kubernetes_namespace.sovereignty_system.metadata[0].name
  }
}
