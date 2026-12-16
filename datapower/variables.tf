##############################################################################
# Cluster
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig file."
  type        = string
  default     = "~/.kube/config"
}

variable "wait_for" {
  description = "Set by the root module (../main.tf): outputs of the modules this one installs after. Leave null when applying this folder on its own."
  type        = any
  default     = null
}

##############################################################################
# Operator: datapower-operator (CASE ibm-datapower-operator)
##############################################################################

variable "namespace" {
  description = "Namespace of the DataPowerService (and of the operator when it's namespace-scoped)."
  type        = string
  default     = "datapower"
  nullable    = false
}

variable "operator_namespace" {
  description = "Where a new DataPower operator is installed: null = namespace-scoped in var.namespace (OwnNamespace); \"openshift-operators\" = cluster-scoped. Ignored when an existing operator is reused. A cluster-scoped install fails if another namespace-scoped DataPower operator exists (for example API Connect's): OLM doesn't allow overlapping owners of the same APIs."
  type        = string
  default     = null
}

variable "operator_install" {
  description = "auto = install the operator unless one already watches var.namespace (a datapower-operator CSV in that namespace, including OLM's copied CSV of a cluster-scoped operator); always = install it; never = expect an existing one (wait for it)."
  type        = string
  default     = "auto"
  nullable    = false

  validation {
    condition     = contains(["auto", "always", "never"], var.operator_install)
    error_message = "operator_install must be auto, always or never."
  }
}

variable "catalog_sources_url" {
  description = "URL of the ibm-datapower-operator CASE catalog source YAML. CASE 1.18.8 = operator 1.18.8 (channel v1.18-sc2), the IBM Integration Software 16.2 level."
  type        = string
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-datapower-operator/1.18.8/OLM/catalog-sources.yaml"
  nullable    = false
}

variable "catalog_source_name" {
  description = "Name of the CatalogSource. null = the name in the CASE YAML (ibm-datapower-operator-catalog)."
  type        = string
  default     = null
}

variable "channel" {
  description = "Subscription channel."
  type        = string
  default     = "v1.18-sc2"
  nullable    = false
}

variable "install_plan_approval" {
  description = "Automatic or Manual."
  type        = string
  default     = "Automatic"
  nullable    = false

  validation {
    condition     = contains(["Automatic", "Manual"], var.install_plan_approval)
    error_message = "install_plan_approval must be Automatic or Manual."
  }
}

variable "create_namespace" {
  description = "Create the namespace if it doesn't exist, when this module installs the operator. (A reused operator already watches an existing namespace.)"
  type        = bool
  default     = true
  nullable    = false
}

variable "create_operator_group" {
  description = "Create an OwnNamespace OperatorGroup when installing a namespace-scoped operator and the namespace has none."
  type        = bool
  default     = true
  nullable    = false
}

variable "create_pull_secret" {
  description = "Create the ibm-entitlement-key pull secret in the namespace if it doesn't exist."
  type        = bool
  default     = true
  nullable    = false
}

variable "entitlement_key" {
  description = "IBM entitlement key (cp.icr.io). Needed only when ibm-entitlement-key doesn't exist in the namespace. export TF_VAR_entitlement_key=<key>"
  type        = string
  default     = ""
  sensitive   = true
  nullable    = false
}

variable "catalog_wait_retries" {
  description = "CatalogSource READY checks, 15 s apart."
  type        = number
  default     = 40
  nullable    = false
}

variable "csv_wait_retries" {
  description = "Operator CSV Succeeded checks, 30 s apart."
  type        = number
  default     = 40
  nullable    = false
}

##############################################################################
# DataPowerService
##############################################################################

variable "instance_name" {
  description = "Name of the DataPowerService (and prefix of its Service, Routes, ConfigMaps and admin secret)."
  type        = string
  default     = "dp-gateway"
  nullable    = false
}

variable "version_channel" {
  description = "spec.version: a firmware channel (11.0-sc2 follows the latest 11.0 fix) or a fixed level such as 11.0.0.3R."
  type        = string
  default     = "11.0-sc2"
  nullable    = false
}

variable "license" {
  description = "spec.license.license. L-MBWD-G64ATA for 11.0 (production, nonproduction, developers); L-PDSS-XG3B9H for developers-limited."
  type        = string
  default     = "L-MBWD-G64ATA"
  nullable    = false
}

variable "license_use" {
  description = "spec.license.use: production, nonproduction, developers or developers-limited."
  type        = string
  default     = "nonproduction"
  nullable    = false

  validation {
    condition     = contains(["production", "nonproduction", "developers", "developers-limited"], var.license_use)
    error_message = "license_use must be production, nonproduction, developers or developers-limited."
  }
}

variable "license_accept" {
  description = "Accept the DataPower license (spec.license.accept)."
  type        = bool
  default     = true
  nullable    = false
}

variable "replicas" {
  description = "DataPower pods."
  type        = number
  default     = 1
  nullable    = false
}

variable "resources" {
  description = "spec.resources (the operator's quickstart sizing by default)."
  type        = any
  default = {
    requests = { cpu = 1, memory = "4Gi" }
    limits   = { memory = "4Gi" }
  }
  nullable = false
}

variable "admin_password" {
  description = "Password of the DataPower admin user. null = generated (tofu output -raw admin_password). Used when the pods first start; change it later in DataPower itself."
  type        = string
  default     = null
  sensitive   = true
}

variable "config_dir" {
  description = "DataPower configuration. *.cfg at the top = the default domain (auto-startup.cfg); each subfolder = an application domain of the same name (<domain>/<domain>.cfg). Each becomes a ConfigMap in dpApp.config. null = ./config next to this module. \"\" = no configuration (the operator's defaults)."
  type        = string
  default     = null
}

variable "routes" {
  description = "Ports to expose, name => { port, termination }. Each gets a Service port and a Route <instance>-<name>. termination: passthrough (DataPower serves TLS), edge (plain HTTP in DataPower, TLS at the router) or none (plain HTTP). webgui needs web-mgmt enabled in the default domain (config/auto-startup.cfg)."
  type = map(object({
    port        = number
    termination = optional(string, "passthrough")
  }))
  default = {
    webgui     = { port = 9090, termination = "passthrough" }
    rest-mgmt  = { port = 5554, termination = "passthrough" }
    rest-proxy = { port = 8000, termination = "edge" }
  }
  nullable = false

  validation {
    condition     = alltrue([for r in values(var.routes) : contains(["passthrough", "edge", "none"], r.termination)])
    error_message = "routes.*.termination must be passthrough, edge or none."
  }
}

variable "service_overrides" {
  description = "Extra DataPowerService spec fields (merged last), e.g. { podTemplate = {...} }."
  type        = any
  default     = {}
  nullable    = false
}

variable "wait_retries" {
  description = "DataPowerService Ready checks, 30 s apart."
  type        = number
  default     = 40
  nullable    = false
}
