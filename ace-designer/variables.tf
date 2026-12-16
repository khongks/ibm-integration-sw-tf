##############################################################################
# Connection
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig file for the target OCP cluster. Used by the providers and the readiness wait scripts. A leading ~ is expanded."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

##############################################################################
# IBM Entitlement Key
##############################################################################

variable "entitlement_key" {
  description = "IBM Entitlement Key used to create the ibm-entitlement-key image pull secret. Can be left empty when an existing operator is reused and the secret already exists in the namespace. Prefer setting it with TF_VAR_entitlement_key."
  type        = string
  nullable    = false
  sensitive   = true
  default     = ""
}

##############################################################################
# 1. IBM App Connect operator catalog (used only when installing the operator)
##############################################################################

variable "catalog_sources_url" {
  description = "URL of the ibm-appconnect CASE catalog-sources.yaml. The CASE version sets the operator version: 13.6.0 gives operator 13.6.0 / ACE 13.0.9.0-r1."
  type        = string
  nullable    = false
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-appconnect/13.6.0/OLM/catalog-sources.yaml"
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
  description = "Namespace where Designer is installed (and the IBM App Connect operator, if this module installs it). Use the ace-dashboard namespace to share its operator."
  type        = string
  nullable    = false
  default     = "ace"
}

variable "operator_namespace" {
  description = "Namespace of the operator Subscription. null = namespace (namespace-scoped, with an OperatorGroup in namespace). \"openshift-operators\" = cluster-scoped: the operator watches all namespaces and no OperatorGroup is created."
  type        = string
  default     = null
}

variable "create_namespace" {
  description = "Manage the namespace with this module (only when it installs the operator). An existing namespace is adopted, not recreated. Set to false to skip it entirely (the namespace must already exist, and destroy will not delete it)."
  type        = bool
  nullable    = false
  default     = true
}

variable "create_operator_group" {
  description = "Create an OperatorGroup in the namespace (only when installing the operator). Set to false if the namespace already has one, because OLM allows only one per namespace."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 3. Operator subscription
##############################################################################

variable "operator_install" {
  description = <<-EOT
    Whether this module installs the IBM App Connect operator:
      auto    install it unless an ibm-appconnect CSV already exists in the
              namespace or in openshift-operators (default)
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

variable "channel" {
  description = "OLM channel for the ibm-appconnect operator. It must match the catalog CASE version (CASE 13.6.0 uses v13.6). CP4I 16.2.1 supports v13.5, v13.6 and v13.7. To list them: oc get packagemanifest ibm-appconnect -n openshift-marketplace -o jsonpath='{.status.channels[*].name}'"
  type        = string
  nullable    = false
  default     = "v13.6"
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
  description = "Number of 30-second retries to wait for the operator CSV to reach Succeeded before the Designer CR is created."
  type        = number
  nullable    = false
  default     = 40
}

##############################################################################
# 4. Designer instance
##############################################################################

variable "instance_name" {
  description = "Name of the DesignerAuthoring custom resource."
  type        = string
  nullable    = false
  default     = "ace-designer"
}

variable "ace_version" {
  description = "ACE version for the Designer spec (for example 13.0.9.0-r1). It must be supported by the installed operator, and the license ID must match it."
  type        = string
  nullable    = false
  default     = "13.0.9.0-r1"
}

variable "replicas" {
  description = "Number of Designer replicas. Use 1 for dev or non-HA, and 3 for HA."
  type        = number
  nullable    = false
  default     = 1

  validation {
    condition     = var.replicas >= 1
    error_message = "replicas must be at least 1."
  }
}

variable "license_accept" {
  description = "Set to true to accept the IBM App Connect license terms."
  type        = bool
  nullable    = false
  default     = true

  validation {
    condition     = var.license_accept
    error_message = "You must accept the license (license_accept = true) to deploy Designer."
  }
}

variable "license" {
  description = <<-EOT
    App Connect license ID. It depends on the ACE version:
      L-RJGW-BUAA2R  ACE 13.0.8.0-r1 to 13.0.9.0-r1 (operator 13.5 / 13.6 / 13.7)
      L-FKNW-4ZEBCP  ACE 13.0.9.1-r1 (operator 13.7)
    See https://www.ibm.com/docs/en/app-connect/13.0?topic=resources-licensing-reference-app-connect-operator
  EOT
  type        = string
  nullable    = false
  default     = "L-RJGW-BUAA2R"
}

variable "license_use" {
  description = "App Connect license use. AppConnectEnterprise* = standalone (the default when this folder is applied on its own). CloudPakForIntegration* = platform mode with the Platform UI Keycloak (set by the 16.2.1 root module); it needs a Platform UI whose operator watches this namespace."
  type        = string
  nullable    = false
  default     = "AppConnectEnterpriseNonProduction"

  validation {
    condition = contains([
      "CloudPakForIntegrationProduction",
      "CloudPakForIntegrationNonProduction",
      "CloudPakForIntegrationNonProductionFREE",
      "AppConnectEnterpriseProduction",
      "AppConnectEnterpriseNonProduction",
      "AppConnectEnterpriseNonProductionFREE",
    ], var.license_use)
    error_message = "license_use must be a valid App Connect value, e.g. CloudPakForIntegrationNonProduction or CloudPakForIntegrationProduction. 'NonProduction'/'Production' are MQ values and the ACE operator rejects them."
  }
}

variable "designer_flows_operation_mode" {
  description = "Which flows Designer can author and test: local (API flows with local connectors, no Switch server needed), all (also event-driven flows and cloud connectors; needs a SwitchServer), or disabled."
  type        = string
  nullable    = false
  default     = "local"

  validation {
    condition     = contains(["local", "all", "disabled"], var.designer_flows_operation_mode)
    error_message = "designer_flows_operation_mode must be 'local', 'all' or 'disabled'."
  }
}

variable "enable_mapping_assist" {
  description = "Turn on Designer's AI-based mapping assist."
  type        = bool
  nullable    = false
  default     = false
}

variable "enable_integration_keycloak" {
  description = "Use the Platform UI (CP4I) Keycloak for authentication and authorization. null = automatic: on when license_use is CloudPakForIntegration* and the Platform UI Keycloak CRD (integrationkeycloakclients.keycloak.integration.ibm.com) is on the cluster; the App Connect webhook requires it in that case."
  type        = bool
  default     = null
}

##############################################################################
# Storage (CouchDB, where Designer keeps its flows)
##############################################################################

variable "storage_type" {
  description = "CouchDB storage type: persistent-claim or ephemeral (flows are lost when the pod restarts)."
  type        = string
  nullable    = false
  default     = "persistent-claim"

  validation {
    condition     = contains(["persistent-claim", "ephemeral"], var.storage_type)
    error_message = "storage_type must be 'persistent-claim' or 'ephemeral'."
  }
}

variable "storage_class" {
  description = "StorageClass for the CouchDB PVC, used only when storage_type = persistent-claim. ReadWriteOnce (block) storage is fine, e.g. ocs-storagecluster-ceph-rbd."
  type        = string
  nullable    = false
  default     = "ocs-storagecluster-ceph-rbd"
}

variable "storage_size" {
  description = "Size of the CouchDB PVC (e.g. 10Gi), used only when storage_type = persistent-claim."
  type        = string
  nullable    = false
  default     = "10Gi"

  validation {
    condition     = can(regex("^[0-9]+(Mi|Gi|Ti)$", var.storage_size))
    error_message = "storage_size must be a Kubernetes quantity such as 10Gi."
  }
}

##############################################################################
# Readiness wait
##############################################################################

variable "designer_wait_retries" {
  description = "Number of 30-second retries to wait for the DesignerAuthoring CR to reach the Ready phase."
  type        = number
  nullable    = false
  default     = 40
}

##############################################################################
# Root module ordering
##############################################################################

variable "wait_for" {
  description = "Used by the root module (../main.tf) to install this module after others: any value; every resource waits for it. Leave null when applying this folder on its own."
  type        = any
  default     = null
}

variable "create_pull_secret" {
  description = "Create the ibm-entitlement-key pull secret when it's missing. The root module sets false when another module in the same apply creates it in this namespace."
  type        = bool
  nullable    = false
  default     = true
}
