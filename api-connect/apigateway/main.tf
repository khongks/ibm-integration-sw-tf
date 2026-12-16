##############################################################################
# api-connect/apigateway: DataPower API Gateway subsystem
#
#   1-3. Operators     ../modules/operators (skipped if already installed)
#        Admin secret  DataPower admin password (generated unless given)
#   4. Gateway         GatewayCluster CR, wait for Ready
#   5. Endpoints       gateway (API invocation) and gateway manager URLs
#
# Register it in Cloud Manager afterwards (Topology > Register service).
# Docs: https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-datapower-api-gateway-subsystem
#
# Standalone root module: providers + ../modules/apigateway. The api-connect root
# module (../main.tf) calls ../modules/apigateway directly; use one or the other.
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

module "apigateway" {
  source = "../modules/apigateway"

  kubeconfig_path               = var.kubeconfig_path
  entitlement_key               = var.entitlement_key
  namespace                     = var.namespace
  create_namespace              = var.create_namespace
  operators                     = var.operators
  instance_name                 = var.instance_name
  apic_version                  = var.apic_version
  profile                       = var.profile
  license_accept                = var.license_accept
  license                       = var.license
  license_use                   = var.license_use
  license_metric                = var.license_metric
  cp4i                          = var.cp4i
  spec_overrides                = var.spec_overrides
  wait_retries                  = var.wait_retries
  admin_password                = var.admin_password
  token_management_enabled      = var.token_management_enabled
  storage_class                 = var.storage_class
  token_management_storage_size = var.token_management_storage_size
}
