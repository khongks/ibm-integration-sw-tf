##############################################################################
# Connection
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig file for the target OCP cluster. Used by the provider and the check/wait scripts. A leading ~ is expanded."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

##############################################################################
# 0. Checks
##############################################################################

variable "operator_install" {
  description = <<-EOT
    Whether this module installs the IBM Cloud Pak foundational services operator:
      auto    install it unless an ibm-common-service-operator CSV already
              exists in the namespace or openshift-operators (default)
      always  always create the Subscription (fails if an unowned one exists)
      never   never install it; only check that the existing one is Succeeded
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
  description = "Fail the plan if cert-manager isn't running. Foundational services 4.x needs it (apply ../cert-manager first)."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 1. CatalogSource (used only when installing, and only if it doesn't exist)
##############################################################################

variable "catalog_sources_url" {
  description = "URL of the ibm-cp-common-services CASE catalog-sources.yaml. The CASE version sets the operator version (4.19.4 = channel v4.19)."
  type        = string
  nullable    = false
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-cp-common-services/4.19.4/OLM/catalog-sources.yaml"
}

variable "catalog_source_name" {
  description = "Name of the CatalogSource defined in catalog_sources_url (and used by the Subscription)."
  type        = string
  nullable    = false
  default     = "opencloud-operators"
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
  description = "Namespace for the operator and its services (simple topology). Created if it doesn't exist; an existing namespace is used and never deleted."
  type        = string
  nullable    = false
  default     = "ibm-common-services"
}

variable "create_operator_group" {
  description = "Create an OperatorGroup in the namespace (only when installing, and only if the namespace has none: OLM allows one per namespace)."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 3. Operator subscription
##############################################################################

variable "channel" {
  description = "OLM channel for ibm-common-service-operator. It must match the CASE version (4.19.x = v4.19). To list them: oc get packagemanifest ibm-common-service-operator -n openshift-marketplace -o jsonpath='{.status.channels[*].name}'"
  type        = string
  nullable    = false
  default     = "v4.19"
}

variable "install_plan_approval" {
  description = "OLM install plan approval: Automatic or Manual. The operator uses the same value for the ODLM Subscription it creates."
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
  default     = 20
}

##############################################################################
# 4. CommonService CR
##############################################################################

variable "license_accept" {
  description = "Set to true to accept the IBM Cloud Pak foundational services license (https://ibm.biz/integration-licenses). Without it the operator doesn't install ODLM."
  type        = bool
  nullable    = false
  default     = true

  validation {
    condition     = var.license_accept
    error_message = "You must accept the license (license_accept = true) to install foundational services."
  }
}

variable "size" {
  description = "Size profile for the foundational services operands: starterset (default), starter, small, medium or large."
  type        = string
  nullable    = false
  default     = "starterset"

  validation {
    condition     = contains(["starterset", "starter", "small", "medium", "large"], var.size)
    error_message = "size must be starterset, starter, small, medium or large."
  }
}

variable "common_service_wait_retries" {
  description = "Number of 30-second retries to wait for the CommonService CR to reach Succeeded."
  type        = number
  nullable    = false
  default     = 40
}

##############################################################################
# 5. Optional OperandRequest
##############################################################################

variable "operands" {
  description = "Operands to request from ODLM, e.g. [\"ibm-im-operator\"]. Empty = none (Cloud Paks request their own). To list them: oc get operandregistry common-service -n <namespace> -o jsonpath='{.spec.operators[*].name}'"
  type        = list(string)
  nullable    = false
  default     = []
}

variable "operand_request_name" {
  description = "Name of the OperandRequest created when operands isn't empty."
  type        = string
  nullable    = false
  default     = "common-service-tf"
}

variable "operand_wait_retries" {
  description = "Number of 30-second retries to wait for the OperandRequest to reach Running."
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
