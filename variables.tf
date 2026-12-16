##############################################################################
# Connection and credentials
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig of the target OpenShift cluster. Used by the providers and by every module's check/wait scripts. A leading ~ is expanded."
  type        = string
  default     = "~/.kube/config"
}

variable "entitlement_key" {
  description = "IBM Entitlement Key for the ibm-entitlement-key pull secrets (cp.icr.io). Set it with: export TF_VAR_entitlement_key=<key>"
  type        = string
  sensitive   = true
  default     = ""
}

variable "mq_admin_password" {
  description = "Password for the MQ web console 'admin' user. null = generated (see output mq_admin_password)."
  type        = string
  sensitive   = true
  default     = null
}

##############################################################################
# Operator scope
##############################################################################

variable "operator_scope" {
  description = <<-EOT
    Where the IBM operators run. App Connect and MQ installed by this root module are always in
    platform mode (Platform UI Keycloak, CloudPakForIntegration licensing); for standalone App
    Connect or MQ, apply their folders on their own.
      cluster    operators in openshift-operators, watching all namespaces. Platform UI in
                 integration; App Connect and MQ in any namespace (default ace and ibm-mq).
      namespace  operators in the Platform UI namespace; App Connect and MQ must be there too
                 (the IBM Integration and App Connect operators have no MultiNamespace mode).
  EOT
  type        = string
  default     = "namespace"

  validation {
    condition     = contains(["cluster", "namespace"], var.operator_scope)
    error_message = "operator_scope must be cluster or namespace."
  }
}

##############################################################################
# What to install
##############################################################################

variable "install_cert_manager" {
  description = "1. Red Hat cert-manager. An existing cert-manager is reused, not reinstalled."
  type        = bool
  default     = true
}

variable "install_foundational_services" {
  description = "2. IBM Cloud Pak foundational services. API Connect does not use it: APIC installs its own Common Services operator in its namespace."
  type        = bool
  default     = false
}

variable "install_platform_ui" {
  description = "3. Platform UI (PlatformNavigator) and its Keycloak."
  type        = bool
  default     = true
}

variable "install_asset_repository" {
  description = "4. Automation assets (AssetRepository), in the Platform UI namespace."
  type        = bool
  default     = false
}

variable "install_mq" {
  description = "5. IBM MQ operator and a queue manager."
  type        = bool
  default     = true
}

variable "install_ace_dashboard" {
  description = "6. IBM App Connect operator and Dashboard."
  type        = bool
  default     = true
}

variable "install_ace_designer" {
  description = "7. App Connect Designer. Reuses the Dashboard's operator when in the same namespace."
  type        = bool
  default     = true
}

variable "install_ace_runtime" {
  description = "8. App Connect IntegrationRuntime built from git. Needs git, curl and the ACE runtime or toolkit locally (ace_runtime.ace_install_dir). It reads the Dashboard at apply time, after the Dashboard is Ready."
  type        = bool
  default     = false
}

variable "install_e2e_monitoring" {
  description = "9. End-to-end monitoring (Monitoring), in the Platform UI namespace. Installed last so the traced namespaces exist."
  type        = bool
  default     = true
}

variable "install_api_connect" {
  description = "10. API Connect (the subsystems are chosen in api_connect, e.g. install_devportal = false). Only one APIC operator can run per cluster."
  type        = bool
  default     = false
}

variable "install_event_endpoint_mgmt" {
  description = "11. Event Endpoint Management (manager + Event Gateway), with the Platform UI Keycloak login."
  type        = bool
  default     = false
}

variable "install_datapower" {
  description = "12. DataPower Gateway (DataPowerService + domain config from datapower/config). Reuses a DataPower operator that already watches its namespace; with API Connect, that's API Connect's namespace by default."
  type        = bool
  default     = false
}

variable "trace_installed_namespaces" {
  description = "Set up end-to-end monitoring trace clients (ServiceAccount, e2em token, RoleBinding, CA ConfigMap) in the MQ and ACE namespaces installed here."
  type        = bool
  default     = true
}

##############################################################################
# Per-module settings
#   Any variable of the module (../<folder>/variables.tf) except
#   kubeconfig_path, entitlement_key, wait_for, require_cert_manager and
#   mq_admin_password. Omitted keys use the module default; unknown keys fail
#   the plan. Where modules share a namespace, the root sets create_namespace,
#   create_operator_group, create_pull_secret and operator_install itself.
##############################################################################

variable "cert_manager" {
  description = "Settings for ../cert-manager, e.g. { create_cluster_issuer = true }."
  type        = any
  default     = {}
}

variable "foundational_services" {
  description = "Settings for ../cp-foundational-services, e.g. { size = \"small\", operands = [\"ibm-im-operator\"] }."
  type        = any
  default     = {}
}

variable "platform_ui" {
  description = "Settings for ../platform-ui, e.g. { namespace = \"integration\", replicas = 1 }."
  type        = any
  default     = {}
}

variable "asset_repository" {
  description = "Settings for ../asset-repository. The namespace defaults to the Platform UI namespace."
  type        = any
  default     = {}
}

variable "mq" {
  description = "Settings for ../mq, e.g. { namespace = \"ibm-mq\", queue_managers = { qm1 = {} } }. cluster_ingress_domain is read from the cluster unless set."
  type        = any
  default     = {}
}

variable "ace_dashboard" {
  description = "Settings for ../ace-dashboard, e.g. { namespace = \"ace\", replicas = 1 }."
  type        = any
  default     = {}
}

variable "ace_designer" {
  description = "Settings for ../ace-designer. The namespace defaults to the Dashboard namespace."
  type        = any
  default     = {}
}

variable "ace_runtime" {
  description = "Settings for ../ace-runtime, e.g. { git_url = \"...\", ace_install_dir = \"...\" }. The namespace and dashboard_name default to the Dashboard's."
  type        = any
  default     = {}
}

variable "e2e_monitoring" {
  description = "Settings for ../e2e-monitoring, e.g. { size = \"medium\", trace_clients = { other-ns = {} } }. The namespace defaults to the Platform UI namespace."
  type        = any
  default     = {}
}

variable "event_endpoint_mgmt" {
  description = "Settings for ../event-endpoint-mgmt, e.g. { namespace = \"eem\", install_gateway = true, storage_class = \"ocs-storagecluster-ceph-rbd\" }. The namespace defaults to eem (operator_scope = cluster) or the Platform UI namespace."
  type        = any
  default     = {}
}

variable "datapower" {
  description = "Settings for ../datapower, e.g. { namespace = \"datapower\", replicas = 1, config_dir = \"./datapower/config\" }. The namespace defaults to API Connect's (reusing its DataPower operator) when install_api_connect, else datapower (operator_scope = cluster) or the Platform UI namespace."
  type        = any
  default     = {}
}

variable "api_connect" {
  description = "Settings for ../api-connect, e.g. { namespace = \"apic\", install_fedapim = false, management = { profile = \"n1xc4.m16\" } }."
  type        = any
  default     = {}
}
