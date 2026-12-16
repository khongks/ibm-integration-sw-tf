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

  admin_secret   = "${var.instance_name}-admin-secret"
  admin_password = coalesce(var.admin_password, random_password.admin.result)
}

##############################################################################
# 1-3. Operators, namespace and pull secret
##############################################################################

module "operators" {
  source = "../operators"
  count  = var.operators_enabled ? 1 : 0

  kubeconfig_path  = var.kubeconfig_path
  namespace        = var.namespace
  owner            = "apic-apigateway"
  entitlement_key  = var.entitlement_key
  create_namespace = var.create_namespace
  # The GatewayCluster is reconciled into a DataPowerService, so the DataPower
  # operator is always required here.
  settings = merge(var.operators, { install_datapower = true })
}

##############################################################################
# DataPower admin secret (spec.adminUser)
##############################################################################

resource "random_password" "admin" {
  length  = 20
  special = false
}

resource "kubectl_manifest" "admin_secret" {
  depends_on       = [module.operators, terraform_data.upstream]
  sensitive_fields = ["stringData"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "Opaque"
    metadata = {
      name      = local.admin_secret
      namespace = var.namespace
    }
    stringData = { password = local.admin_password }
  })
}

##############################################################################
# 4. GatewayCluster CR
##############################################################################

module "gateway" {
  source     = "../subsystem"
  depends_on = [module.operators, terraform_data.upstream, kubectl_manifest.admin_secret]

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  api_version     = "gateway.apiconnect.ibm.com/v1beta1"
  kind            = "GatewayCluster"
  plural          = "gatewayclusters"
  name            = var.instance_name
  annotations     = { "apiconnect-operator/cp4i" = tostring(var.cp4i) }
  wait_retries    = var.wait_retries

  spec = merge(
    {
      version                               = var.apic_version
      profile                               = var.profile
      license                               = local.license
      apicGatewayServiceV5CompatibilityMode = false
      adminUser                             = { secretName = local.admin_secret }
      mtlsValidateClient                    = true
      tokenManagementService = {
        enabled = var.token_management_enabled
        storage = merge(
          { volumeSize = var.token_management_storage_size },
          var.storage_class == null ? {} : { storageClassName = var.storage_class }
        )
      }
    },
    var.spec_overrides,
  )
}
