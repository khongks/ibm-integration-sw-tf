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



# Ordering hook for the root module (see var.upstream).
resource "terraform_data" "upstream" {
  input = var.upstream
}

locals {
  kubeconfig = pathexpand(var.kubeconfig_path)

  license = merge(
    { accept = var.license_accept, license = var.license, use = var.license_use },
    var.license_metric == null ? {} : { metric = var.license_metric }
  )

  # n1 profiles need shared storage; n3 profiles use dedicated storage.
  storage_type = startswith(var.profile, "n1") ? "shared" : "dedicated"
  volume_claim = merge(
    { volumeSize = var.storage_size },
    var.storage_class == null ? {} : { storageClassName = var.storage_class }
  )
}

##############################################################################
# 1-3. Operators, namespace and pull secret
##############################################################################

module "operators" {
  source = "../operators"
  count  = var.operators_enabled ? 1 : 0

  kubeconfig_path  = var.kubeconfig_path
  namespace        = var.namespace
  owner            = "apic-analytics"
  entitlement_key  = var.entitlement_key
  create_namespace = var.create_namespace
  settings         = var.operators
}

##############################################################################
# 4. AnalyticsCluster CR
##############################################################################

module "analytics" {
  source     = "../subsystem"
  depends_on = [module.operators, terraform_data.upstream]

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  api_version     = "analytics.apiconnect.ibm.com/v1beta1"
  kind            = "AnalyticsCluster"
  plural          = "analyticsclusters"
  name            = var.instance_name
  annotations     = { "apiconnect-operator/cp4i" = tostring(var.cp4i) }
  wait_retries    = var.wait_retries

  spec = merge(
    {
      version                    = var.apic_version
      profile                    = var.profile
      license                    = local.license
      analyticsMode              = var.analytics_mode
      devPortalMode              = var.devportal_mode
      federatedAPIManagementMode = var.federated_api_management_mode
      storage = merge(
        {
          type   = local.storage_type
          shared = { volumeClaimTemplate = local.volume_claim }
        },
        local.storage_type == "dedicated" ? {
          master = { volumeClaimTemplate = { for k, v in local.volume_claim : k => v if k == "storageClassName" } }
        } : {}
      )
    },
    var.spec_overrides,
  )
}
