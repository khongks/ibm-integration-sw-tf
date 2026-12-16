variable "kubeconfig_path" {
  description = "Kubeconfig used by the check and wait scripts. A leading ~ is expanded."
  type        = string
}

variable "namespace" {
  description = "The single namespace that holds the operators and every API Connect component."
  type        = string
}

variable "owner" {
  description = "Owner label value (ibm-integration-tf/owner) for objects this call creates, e.g. apic-management."
  type        = string
}

variable "entitlement_key" {
  description = "IBM Entitlement Key. Only needed when ibm-entitlement-key doesn't exist in the namespace yet."
  type        = string
  sensitive   = true
  default     = ""
}

variable "create_namespace" {
  description = "Create the namespace if it doesn't exist. A namespace this module didn't create is never modified or deleted."
  type        = bool
  default     = true
}

variable "settings" {
  description = "Operator settings. See the operators variable in any component module."
  type = object({
    install                     = optional(string, "auto")
    install_datapower           = optional(bool, true)
    install_common_services     = optional(bool, true)
    apic_catalog_url            = optional(string, "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-apiconnect/8.4.0/OLM/catalog-sources.yaml")
    apic_channel                = optional(string, "v8.4")
    datapower_catalog_url       = optional(string, "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-datapower-operator/1.18.8/OLM/catalog-sources.yaml")
    datapower_channel           = optional(string, "v1.18-sc2")
    common_services_catalog_url = optional(string, "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-cp-common-services/4.19.4/OLM/catalog-sources.yaml")
    common_services_channel     = optional(string, "v4.19")
    create_operator_group       = optional(bool, true)
    install_plan_approval       = optional(string, "Automatic")
    catalog_wait_retries        = optional(number, 20)
    csv_wait_retries            = optional(number, 40)
    require_cert_manager        = optional(bool, true)
  })
  default = {}

  validation {
    condition     = contains(["auto", "always", "never"], var.settings.install)
    error_message = "operators.install must be 'auto', 'always' or 'never'."
  }
  validation {
    condition     = contains(["Automatic", "Manual"], var.settings.install_plan_approval)
    error_message = "operators.install_plan_approval must be 'Automatic' or 'Manual'."
  }
}

##############################################################################
# Root module ordering
##############################################################################

variable "wait_for" {
  description = "Used by the root module (../main.tf) to install this module after others: any value; every resource waits for it. Leave null when applying this folder on its own."
  type        = any
  default     = null
}
