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
  description = "IBM Entitlement Key for the ibm-entitlement-key pull secret (OpenSearch, collector and UI images are on cp.icr.io). Only needed if the secret doesn't exist in the namespace yet (Platform UI creates it in 'integration'). Prefer TF_VAR_entitlement_key."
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
    Whether this module installs the end-to-end monitoring operator:
      auto    install it unless an ibm-integration-monitoring CSV already
              exists in the namespace or openshift-operators (default)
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
  description = "Fail the plan if cert-manager isn't running. End-to-end monitoring needs it (../cert-manager)."
  type        = bool
  nullable    = false
  default     = true
}

variable "require_platform_ui" {
  description = "Fail the plan if Platform UI isn't installed. The operator registers the monitoring UI as a Platform UI Keycloak client (IntegrationKeycloakClient), so install ../platform-ui first, in the same namespace."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 1. Operator catalog (used only when installing the operator)
##############################################################################

variable "catalog_sources_url" {
  description = "URL of the ibm-integration-monitoring CASE catalog source. CASE 1.0.3 = operator 1.0.3 = Monitoring 12.4.17 (1.0.2 = 12.4.13 is the version listed for IBM Integration Software 16.2.1)."
  type        = string
  nullable    = false
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-integration-monitoring/1.0.3/OLM/catalog-sources-linux-amd64.yaml"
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
  description = "Namespace for the operator and the Monitoring instance. Defaults to the Platform UI namespace, so the UI is registered with its Keycloak and the existing OperatorGroup and pull secret are reused."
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
  description = "Create the namespace if it doesn't exist (only when installing the operator). An existing namespace created by someone else is never adopted."
  type        = bool
  nullable    = false
  default     = true
}

variable "create_operator_group" {
  description = "Create an OperatorGroup if the namespace has none (only when installing the operator). OLM allows only one per namespace; an existing one is reused."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 3. Subscription
##############################################################################

variable "channel" {
  description = "OLM channel for ibm-integration-monitoring. CASE 1.0.x uses v1.0."
  type        = string
  nullable    = false
  default     = "v1.0"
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
  description = "Number of 30-second retries to wait for the operator CSV to reach Succeeded."
  type        = number
  nullable    = false
  default     = 40
}

##############################################################################
# 4. Monitoring instance
##############################################################################

variable "instance_name" {
  description = "Name of the Monitoring CR. The operator creates the Role <name>-e2em-traces that trace clients bind to."
  type        = string
  nullable    = false
  default     = "e2e-monitoring"
}

variable "monitoring_version" {
  description = "spec.version of the Monitoring CR. Operator 1.0.3 deploys 12.4.17 (1.0.2: 12.4.13)."
  type        = string
  nullable    = false
  default     = "12.4.17"
}

variable "license_accept" {
  description = "Set to true to accept the IBM Integration Software license terms."
  type        = bool
  nullable    = false
  default     = true

  validation {
    condition     = var.license_accept
    error_message = "You must accept the license (license_accept = true) to deploy end-to-end monitoring."
  }
}

variable "license" {
  description = "License ID. It must match monitoring_version: 12.4.17 takes L-ZQRR-PJL9T4 (IBM Integration) or L-JUCL-7PARRZ (Reserved); 12.4.13 takes L-VCNK-GTT2F3 or L-DPTV-SYNAFJ; all versions also take the older L-VEMB-RABZSN / L-UHEB-WGGTYF. The Monitoring status lists the licenses per version."
  type        = string
  nullable    = false
  default     = "L-ZQRR-PJL9T4"

  validation {
    condition     = contains(["L-ZQRR-PJL9T4", "L-JUCL-7PARRZ", "L-VCNK-GTT2F3", "L-DPTV-SYNAFJ", "L-VEMB-RABZSN", "L-UHEB-WGGTYF"], var.license)
    error_message = "license must be one of L-ZQRR-PJL9T4, L-JUCL-7PARRZ (12.4.17), L-VCNK-GTT2F3, L-DPTV-SYNAFJ (12.4.13), L-VEMB-RABZSN, L-UHEB-WGGTYF."
  }
}

variable "size" {
  description = <<-EOT
    Sizing profile (from the operator's examples):
      small   1 collector, 1 OpenSearch node (2Gi data),  1 UI   (dev / PoC)
      medium  2 collectors, 3 OpenSearch nodes (16Gi data), 1 UI
      large   3 collectors, 3 OpenSearch nodes (60Gi data), 2 UI
  EOT
  type        = string
  nullable    = false
  default     = "small"

  validation {
    condition     = contains(["small", "medium", "large"], var.size)
    error_message = "size must be 'small', 'medium' or 'large'."
  }
}

variable "storage_class" {
  description = "Block StorageClass with ReadWriteOnce volumes for the OpenSearch datastore (spec.datastore.storage.class)."
  type        = string
  nullable    = false
  default     = "ocs-storagecluster-ceph-rbd"
}

variable "data_storage_size" {
  description = "Override the OpenSearch data volume size (e.g. 20Gi). null = the size profile's value."
  type        = string
  default     = null
}

variable "deployment_storage_size" {
  description = "Override the OpenSearch deployment volume size. null = the size profile's value."
  type        = string
  default     = null
}

variable "data_retention_days" {
  description = "Days to keep monitoring data in OpenSearch (spec.configurations.monitoringDataRetention). null = operator default (7)."
  type        = number
  default     = null
}

variable "rule_violation_schedule" {
  description = "Cron schedule for the rule-violation job (spec.configurations.ruleViolation.schedule), e.g. \"*/15 * * * *\". null = operator default."
  type        = string
  default     = null
}

variable "ui_route_host" {
  description = "Custom hostname for the monitoring UI Route (spec.ui.route.host). null = generated by OpenShift."
  type        = string
  default     = null
}

variable "spec_overrides" {
  description = "Extra top-level spec fields merged over the generated spec (a key replaces the whole generated block), e.g. { configurations = { mailConfig = {...} } }. See: oc explain monitoring.spec"
  type        = any
  nullable    = false
  default     = {}
}

variable "monitoring_wait_retries" {
  description = "Number of 30-second retries to wait for the Monitoring CR to become Ready."
  type        = number
  nullable    = false
  default     = 60
}

##############################################################################
# 5. Trace clients
##############################################################################

variable "trace_clients" {
  description = <<-EOT
    Namespaces whose queue managers / integration runtimes / gateways send
    traces, keyed by namespace. For each, this module creates a ServiceAccount
    and its token Secret "e2em" in that namespace, a RoleBinding to
    <instance_name>-e2em-traces, and (optionally) a ConfigMap with the
    OpenShift service CA (key service-ca.crt). The namespaces must exist.
    Example: { mq = {}, ace = { create_ca_configmap = false } }
  EOT
  nullable    = false
  type = map(object({
    service_account     = optional(string, "e2em")
    create_ca_configmap = optional(bool, true)
    ca_configmap_name   = optional(string, "e2em-ca")
  }))
  default = {}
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
