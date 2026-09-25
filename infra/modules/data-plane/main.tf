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
  node_type    = var.node_type
  node_count   = var.node_count
  tags         = concat(["sovereignty", "jurisdiction-${var.jurisdiction}"], var.tags)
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
