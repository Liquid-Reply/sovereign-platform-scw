terraform {
  required_version = ">= 1.5"

  required_providers {
    scaleway = {
      source  = "scaleway/scaleway"
      version = "~> 2.66"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.30"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.13"
    }
  }

  # Each plane keeps its own state. See README "Why one root module per plane".
  # Uncomment and point at a bucket in the matching jurisdiction: control-plane
  # state lists every tenant and its jurisdiction, which is itself sensitive.
  #
  # backend "s3" {
  #   bucket                      = "tfstate-sovereignty-fr"
  #   key                         = "PLANE.tfstate"
  #   region                      = "fr-par"
  #   endpoints                   = { s3 = "https://s3.fr-par.scw.cloud" }
  #   skip_credentials_validation = true
  #   skip_region_validation      = true
  #   skip_requesting_account_id  = true
  #   skip_s3_checksum            = true
  #   use_path_style              = true
  # }
}
