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
# 0. Existing cert-manager check
##############################################################################

variable "operator_install" {
  description = <<-EOT
    Whether this module installs the cert-manager Operator for Red Hat OpenShift:
      auto    install it unless cert-manager already runs on the cluster
              (a Red Hat or IBM cert-manager CSV, or a cert-manager-webhook
              Deployment in any namespace) (default)
      always  always create the Namespace, OperatorGroup and Subscription
      never   never install it; only check that cert-manager is running
  EOT
  type        = string
  nullable    = false
  default     = "auto"

  validation {
    condition     = contains(["auto", "always", "never"], var.operator_install)
    error_message = "operator_install must be 'auto', 'always' or 'never'."
  }
}

##############################################################################
# 1-3. Operator
##############################################################################

variable "operator_namespace" {
  description = "Namespace for the operator (Red Hat's default is cert-manager-operator). cert-manager itself always runs in the cert-manager namespace, which the operator creates."
  type        = string
  nullable    = false
  default     = "cert-manager-operator"
}

variable "create_operator_group" {
  description = "Create an OperatorGroup in operator_namespace (only when installing). Set to false if the namespace already has one, because OLM allows only one per namespace."
  type        = bool
  nullable    = false
  default     = true
}

variable "catalog_source" {
  description = "CatalogSource that provides openshift-cert-manager-operator (in openshift-marketplace)."
  type        = string
  nullable    = false
  default     = "redhat-operators"
}

variable "channel" {
  description = "OLM channel. stable-v1 follows the latest 1.x release; stable-v1.<minor> pins a minor version. To list them: oc get packagemanifest openshift-cert-manager-operator -n openshift-marketplace -o jsonpath='{.status.channels[*].name}'"
  type        = string
  nullable    = false
  default     = "stable-v1"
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

##############################################################################
# 5. Optional ClusterIssuer
##############################################################################

variable "create_cluster_issuer" {
  description = "Create a self-signed ClusterIssuer. Skipped if one with the same name already exists and wasn't created by this module."
  type        = bool
  nullable    = false
  default     = false
}

variable "cluster_issuer_name" {
  description = "Name of the self-signed ClusterIssuer."
  type        = string
  nullable    = false
  default     = "selfsigned-cluster-issuer"
}

##############################################################################
# Readiness waits
##############################################################################

variable "csv_wait_retries" {
  description = "Number of 30-second retries to wait for the operator CSV to reach Succeeded."
  type        = number
  nullable    = false
  default     = 20
}

variable "operand_wait_retries" {
  description = "Number of 15-second retries to wait for the cert-manager Deployments to become Available."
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
