##############################################################################
# api-connect/analytics: API Connect analytics subsystem
#
#   1-3. Operators     ../modules/operators (skipped if already installed)
#   4. Analytics       AnalyticsCluster CR, wait for Ready
#   5. Endpoints       ingestion endpoint (register it in Cloud Manager)
#
# devportal and fedapim reference this CR (analyticsRef), so apply it before
# them with devportal_mode / federated_api_management_mode switched on.
# Docs: https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-analytics-subsystem
#
# Standalone root module: providers + ../modules/analytics. The api-connect root
# module (../main.tf) calls ../modules/analytics directly; use one or the other.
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
  }
}

provider "kubernetes" {
  config_path = pathexpand(var.kubeconfig_path)
}

provider "kubectl" {
  config_path      = pathexpand(var.kubeconfig_path)
  load_config_file = true
}

module "analytics" {
  source = "../modules/analytics"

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
  analytics_mode                = var.analytics_mode
  devportal_mode                = var.devportal_mode
  federated_api_management_mode = var.federated_api_management_mode
  storage_class                 = var.storage_class
  storage_size                  = var.storage_size
}
