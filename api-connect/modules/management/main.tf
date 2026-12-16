##############################################################################
# api-connect/management: API Connect management subsystem
#
#   1-3. Operators     ../modules/operators (skipped if already installed)
#   4. Management      ManagementCluster CR, wait for Ready
#   5. Endpoints       Cloud Manager / API Manager / Platform API URLs
#
# Apply this one first: the other subsystems register with it.
# Docs: https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-management-subsystem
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
}

##############################################################################
# 1-3. Operators, namespace and pull secret
##############################################################################

module "operators" {
  source = "../operators"
  count  = var.operators_enabled ? 1 : 0

  kubeconfig_path  = var.kubeconfig_path
  namespace        = var.namespace
  owner            = "apic-management"
  entitlement_key  = var.entitlement_key
  create_namespace = var.create_namespace
  settings         = var.operators
}

##############################################################################
# 4. ManagementCluster CR
##############################################################################

module "management" {
  source     = "../subsystem"
  depends_on = [module.operators, terraform_data.upstream]

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  api_version     = "management.apiconnect.ibm.com/v1beta1"
  kind            = "ManagementCluster"
  plural          = "managementclusters"
  name            = var.instance_name
  annotations     = { "apiconnect-operator/cp4i" = tostring(var.cp4i) }
  wait_retries    = var.wait_retries

  spec = merge(
    {
      version = var.apic_version
      profile = var.profile
      license = local.license
    },
    var.storage_class == null ? {} : {
      databaseVolumeClaimTemplate = { storageClassName = var.storage_class }
    },
    var.spec_overrides,
  )
}
