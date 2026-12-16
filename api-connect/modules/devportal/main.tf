##############################################################################
# api-connect/devportal: Developer Portal subsystem
#
#   1-3. Operators     ../modules/operators (skipped if already installed)
#        Secrets       admin password + config encryption key (generated)
#   4. Dev Portal      DevPortalCluster CR (analyticsRef), wait for Ready
#   5. Endpoints       portal UI and admin URLs
#
# Needs: ../analytics applied in the same namespace with devportal_mode = true.
# Only one Developer Portal can reference a given analytics cluster.
# Docs: https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-developer-portal-subsystem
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
  kubeconfig          = pathexpand(var.kubeconfig_path)
  analytics_namespace = coalesce(var.analytics_namespace, var.namespace)

  license = merge(
    { accept = var.license_accept, license = var.license, use = var.license_use },
    var.license_metric == null ? {} : { metric = var.license_metric }
  )

  admin_secret   = "${var.instance_name}-admin-secret"
  enc_secret     = "${var.instance_name}-enc-key"
  admin_password = coalesce(var.admin_password, random_password.admin.result)
}

##############################################################################
# Inputs: the analytics cluster this portal reports to
##############################################################################

data "external" "analytics" {
  program = ["/bin/bash", "-c", <<-EOT
    export KUBECONFIG="${local.kubeconfig}"
    MODE=$(kubectl get analyticsclusters.analytics.apiconnect.ibm.com "${var.analytics_name}" \
      -n "${local.analytics_namespace}" -o jsonpath='{.spec.devPortalMode}' 2>/dev/null) || MODE=missing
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
      error_message = "AnalyticsCluster ${var.analytics_name} has devPortalMode off. Set devportal_mode = true in ../analytics and apply it first."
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
  owner            = "apic-devportal"
  entitlement_key  = var.entitlement_key
  create_namespace = var.create_namespace
  settings         = var.operators
}

##############################################################################
# Secrets: admin password (spec.adminUser) and encryption key (spec.encryptionSecret)
# Create them before the CR: otherwise a random admin password is generated
# and can persist in the database after the CR is deleted.
##############################################################################

resource "random_password" "admin" {
  length  = 20
  special = false
}

resource "random_password" "encryption_key" {
  length  = 32
  special = false
}

resource "kubectl_manifest" "admin_secret" {
  depends_on       = [module.operators, terraform_data.upstream]
  sensitive_fields = ["stringData"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "Opaque"
    metadata   = { name = local.admin_secret, namespace = var.namespace }
    stringData = { password = local.admin_password }
  })
}

resource "kubectl_manifest" "encryption_secret" {
  depends_on       = [module.operators, terraform_data.upstream]
  sensitive_fields = ["stringData"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "Opaque"
    metadata   = { name = local.enc_secret, namespace = var.namespace }
    stringData = { PORTAL_SERVER_CONFIG_ENCRYPTION_KEY = random_password.encryption_key.result }
  })

  # Changing the key makes existing portal data unreadable.
  lifecycle {
    ignore_changes = [yaml_body]
  }
}

##############################################################################
# 4. DevPortalCluster CR
##############################################################################

module "devportal" {
  source = "../subsystem"
  depends_on = [
    terraform_data.preflight,
    module.operators, terraform_data.upstream,
    kubectl_manifest.admin_secret,
    kubectl_manifest.encryption_secret,
  ]

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  api_version     = "devportal.apiconnect.ibm.com/v1beta1"
  kind            = "DevPortalCluster"
  plural          = "devportalclusters"
  name            = var.instance_name
  annotations     = { "apiconnect-operator/cp4i" = tostring(var.cp4i) }
  wait_retries    = var.wait_retries

  spec = merge(
    {
      version          = var.apic_version
      profile          = var.profile
      license          = local.license
      adminUser        = { secretName = local.admin_secret }
      encryptionSecret = { secretName = local.enc_secret }
      analyticsRef     = { name = var.analytics_name, namespace = local.analytics_namespace }
      isStandalone     = var.is_standalone
    },
    var.spec_overrides,
  )
}
