##############################################################################
# api-connect/nanogateway: DataPower Nano Gateway subsystem
#
#   0. Check           Gateway API CRDs, wildcard routes, existing operators
#   1-3. Operators     ../modules/operators (skipped if already installed)
#   4. Nano operator   ibm-nanogw-crds.yaml + ibm-nanogw.yaml   (skipped if installed)
#   5. Valkey          operator + TLS (cert-manager) + secret + standalone CR
#                      (skipped if you bring your own Redis 7+ with redis_hosts)
#   6. Nano Gateway    NanoGatewayCluster CR, wait for Ready
#
# Needs the API Connect 12.1.1.4 release_files.zip from IBM Fix Central,
# extracted; set release_files_dir to that folder.
# Docs: https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-datapower-nano-gateway-subsystem
#
# Standalone root module: providers + ../modules/nanogateway. The api-connect root
# module (../main.tf) calls ../modules/nanogateway directly; use one or the other.
##############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~> 1.14"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.20.0, < 4.0.0"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "kubernetes" {
  config_path = pathexpand(var.kubeconfig_path)
}

provider "kubectl" {
  config_path      = pathexpand(var.kubeconfig_path)
  load_config_file = true
}

module "nanogateway" {
  source = "../modules/nanogateway"

  kubeconfig_path         = var.kubeconfig_path
  entitlement_key         = var.entitlement_key
  namespace               = var.namespace
  create_namespace        = var.create_namespace
  operators               = var.operators
  instance_name           = var.instance_name
  apic_version            = var.apic_version
  profile                 = var.profile
  license_accept          = var.license_accept
  license                 = var.license
  license_use             = var.license_use
  license_metric          = var.license_metric
  cp4i                    = var.cp4i
  spec_overrides          = var.spec_overrides
  wait_retries            = var.wait_retries
  image_registry          = var.image_registry
  gateway_domain          = var.gateway_domain
  enable_wildcard_routes  = var.enable_wildcard_routes
  release_files_dir       = var.release_files_dir
  nano_image_registry     = var.nano_image_registry
  nano_operator_install   = var.nano_operator_install
  nano_operator_namespace = var.nano_operator_namespace
  redis_hosts             = var.redis_hosts
  redis_port              = var.redis_port
  redis_credential_secret = var.redis_credential_secret
  redis_tls_secret        = var.redis_tls_secret
  valkey_operator_install = var.valkey_operator_install
  valkey_storage_size     = var.valkey_storage_size
  storage_class           = var.storage_class
}
