##############################################################################
# Connection
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig file for the target OCP cluster. Used by the providers and the check/wait scripts. A leading ~ is expanded."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

##############################################################################
# IBM Entitlement Key
##############################################################################

variable "entitlement_key" {
  description = "IBM Entitlement Key for the ibm-entitlement-key pull secret (Platform UI and Keycloak images come from cp.icr.io). Only needed when the secret doesn't exist yet in the namespace. Prefer TF_VAR_entitlement_key."
  type        = string
  nullable    = false
  sensitive   = true
  default     = ""
}

##############################################################################
# 0. Checks
##############################################################################

variable "operator_install" {
  description = <<-EOT
    Whether this module installs the Platform UI operator:
      auto    install it unless an ibm-integration-platform-navigator CSV
              already exists in the namespace or openshift-operators (default)
      always  always create the CatalogSource, OperatorGroup and Subscription
      never   never install it; the operator must already serve the namespace
  EOT
  type        = string
  nullable    = false
  default     = "auto"

  validation {
    condition     = contains(["auto", "always", "never"], var.operator_install)
    error_message = "operator_install must be 'auto', 'always' or 'never'."
  }
}

variable "require_cert_manager" {
  description = "Fail the plan if cert-manager isn't running (apply ../cert-manager first)."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 1. Catalog (used only when installing the operator)
##############################################################################

variable "catalog_sources_url" {
  description = "URL of the ibm-integration-platform-navigator CASE catalog-sources.yaml. The CASE version is the operator version: 9.0.x = CP4I 16.2.1 (channel v9.0), 8.3.x = 16.2.0 (v8.3-sc2)."
  type        = string
  nullable    = false
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-integration-platform-navigator/9.0.2/OLM/catalog-sources.yaml"
}

variable "catalog_source_name" {
  description = "Optional override for the CatalogSource name. Leave null to read it from the fetched YAML."
  type        = string
  default     = null
}

variable "catalog_wait_retries" {
  description = "Number of 15-second retries to wait for the CatalogSource to become READY."
  type        = number
  nullable    = false
  default     = 20
}

##############################################################################
# 2. Namespace
##############################################################################

variable "namespace" {
  description = "Namespace for the Platform UI operator and instance."
  type        = string
  nullable    = false
  default     = "integration"
}

variable "operator_namespace" {
  description = "Namespace of the operator Subscription. null = namespace (namespace-scoped, with an OperatorGroup in namespace). \"openshift-operators\" = cluster-scoped: the operator watches all namespaces and no OperatorGroup is created."
  type        = string
  default     = null
}

variable "create_namespace" {
  description = "Create the namespace (only when installing the operator, and only if it doesn't exist). An existing namespace this module didn't create is never modified or deleted."
  type        = bool
  nullable    = false
  default     = true
}

variable "create_operator_group" {
  description = "Create an OperatorGroup (only when installing, and only if the namespace has none: OLM allows one per namespace)."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 3. Operator subscription
##############################################################################

variable "channel" {
  description = "OLM channel. It must match the CASE version: v9.0 for 9.0.x (16.2.1), v8.3-sc2 for 8.3.x (16.2.0). To list them: oc get packagemanifest ibm-integration-platform-navigator -n openshift-marketplace -o jsonpath='{.status.channels[*].name}'"
  type        = string
  nullable    = false
  default     = "v9.0"
}

variable "install_plan_approval" {
  description = "OLM install plan approval: Automatic or Manual."
  type        = string
  nullable    = false
  default     = "Automatic"

  validation {
    condition     = contains(["Automatic", "Manual"], var.install_plan_approval)
    error_message = "install_plan_approval must be 'Automatic' or 'Manual'."
  }
}

variable "csv_wait_retries" {
  description = "Number of 30-second retries to wait for the operator CSV to reach Succeeded before the PlatformNavigator CR is created."
  type        = number
  nullable    = false
  default     = 40
}

##############################################################################
# 4. Platform UI instance
##############################################################################

variable "instance_name" {
  description = "Name of the PlatformNavigator custom resource."
  type        = string
  nullable    = false
  default     = "platform-navigator"
}

variable "integration_version" {
  description = "CP4I version for the PlatformNavigator spec (e.g. 16.2.1). It must be supported by the installed operator: 9.0.x supports 16.2.1, 8.3.x up to 16.2.0.x."
  type        = string
  nullable    = false
  default     = "16.2.1"
}

variable "replicas" {
  description = "Number of Platform UI replicas. Use 1 for dev or non-HA, and 3 for HA."
  type        = number
  nullable    = false
  default     = 3

  validation {
    condition     = var.replicas >= 1
    error_message = "replicas must be at least 1."
  }
}

variable "license_accept" {
  description = "Set to true to accept the IBM Cloud Pak for Integration license terms."
  type        = bool
  nullable    = false
  default     = true

  validation {
    condition     = var.license_accept
    error_message = "You must accept the license (license_accept = true) to deploy Platform UI."
  }
}

variable "license" {
  description = <<-EOT
    CP4I license ID. The operator only accepts IDs that match the version:
      16.2.1  L-VCNK-GTT2F3 or L-DPTV-SYNAFJ
      16.2.0  L-VEMB-RABZSN or L-UHEB-WGGTYF
    See https://ibm.biz/integration-licenses to pick the one for your entitlement.
  EOT
  type        = string
  nullable    = false
  default     = "L-VCNK-GTT2F3"

  validation {
    condition     = can(regex("^L-[A-Z0-9]{4}-[A-Z0-9]{6}$", var.license))
    error_message = "license must look like L-XXXX-XXXXXX."
  }
}

variable "spec_overrides" {
  description = "Extra top-level PlatformNavigator spec fields merged into the CR, e.g. { uiHostname = \"cp4i.apps.example.com\" } or { nodeSelector = { ... } }. See: oc explain platformnavigator.spec"
  type        = any
  nullable    = false
  default     = {}
}

variable "platform_ui_wait_retries" {
  description = "Number of 30-second retries to wait for the PlatformNavigator to become Ready (first install, including Keycloak, often takes 20-40 minutes)."
  type        = number
  nullable    = false
  default     = 90
}

##############################################################################
# Root module ordering
##############################################################################

variable "wait_for" {
  description = "Used by the root module (../main.tf) to install this module after others: any value; every resource waits for it. Leave null when applying this folder on its own."
  type        = any
  default     = null
}
