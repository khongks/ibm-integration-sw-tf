##############################################################################
# api-connect/fedapim: Federated API Management subsystem
#
#   1-3. Operators     ../modules/operators (skipped if already installed)
#   4. FAM             FederatedAPIManagementCluster CR (analyticsRef), wait for Ready
#   5. Endpoints       UI and admin (runtime mTLS) URLs
#
# Needs: ../analytics applied with federated_api_management_mode = true.
# Only one Federated API Management instance can reference a given analytics cluster.
# Docs: https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-federated-api-management-subsystem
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
  kubeconfig          = pathexpand(var.kubeconfig_path)
  analytics_namespace = coalesce(var.analytics_namespace, var.namespace)

  license = merge(
    { accept = var.license_accept, license = var.license, use = var.license_use },
    var.license_metric == null ? {} : { metric = var.license_metric }
  )
}

##############################################################################
# Inputs: the analytics cluster this FAM instance reports to
##############################################################################

data "external" "analytics" {
  program = ["/bin/bash", "-c", <<-EOT
    export KUBECONFIG="${local.kubeconfig}"
    MODE=$(kubectl get analyticsclusters.analytics.apiconnect.ibm.com "${var.analytics_name}" \
      -n "${local.analytics_namespace}" -o jsonpath='{.spec.federatedAPIManagementMode}' 2>/dev/null) || MODE=missing
    printf '{"mode":"%s"}' "$${MODE:-false}"
  EOT
  ]
}

resource "terraform_data" "preflight" {
  lifecycle {
    precondition {
      condition     = !var.check_analytics || data.external.analytics.result.mode != "missing"
      error_message = "AnalyticsCluster ${local.analytics_namespace}/${var.analytics_name} not found. Apply ../analytics first, or set install_analytics = true in the api-connect root module."
    }
    precondition {
      condition     = !var.check_analytics || data.external.analytics.result.mode == "true" || data.external.analytics.result.mode == "missing"
      error_message = "AnalyticsCluster ${var.analytics_name} has federatedAPIManagementMode off. Set federated_api_management_mode = true in ../analytics and apply it first."
    }
  }
}

##############################################################################
# 1-3. Operators, namespace and pull secret
##############################################################################

module "operators" {
  source = "../operators"
  count  = var.operators_enabled ? 1 : 0

  kubeconfig_path  = var.kubeconfig_path
  namespace        = var.namespace
  owner            = "apic-fedapim"
  entitlement_key  = var.entitlement_key
  create_namespace = var.create_namespace
  settings         = var.operators
}

##############################################################################
# 4. FederatedAPIManagementCluster CR
##############################################################################

module "fam" {
  source     = "../subsystem"
  depends_on = [terraform_data.preflight, module.operators, terraform_data.upstream]

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  api_version     = "federatedapimanagement.apiconnect.ibm.com/v1beta1"
  kind            = "FederatedAPIManagementCluster"
  plural          = "federatedapimanagementclusters"
  name            = var.instance_name
  annotations     = { "apiconnect-operator/cp4i" = tostring(var.cp4i) }
  wait_retries    = var.wait_retries

  spec = merge(
    {
      version      = var.apic_version
      profile      = var.profile
      license      = local.license
      analyticsRef = { name = var.analytics_name, namespace = local.analytics_namespace }
    },
    var.spec_overrides,
  )
}
