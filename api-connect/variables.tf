##############################################################################
# Which subsystems to install
##############################################################################

variable "install_management" {
  description = "Install the management subsystem (ManagementCluster)."
  type        = bool
  nullable    = false
  default     = true
}

variable "install_apigateway" {
  description = "Install the DataPower API Gateway subsystem (GatewayCluster). Also turns on the DataPower operator."
  type        = bool
  nullable    = false
  default     = true
}

variable "install_analytics" {
  description = "Install the analytics subsystem (AnalyticsCluster). devportal and fedapim wait for it when it's in the same apply."
  type        = bool
  nullable    = false
  default     = true
}

variable "install_devportal" {
  description = "Install the Developer Portal subsystem (DevPortalCluster). Needs analytics with devportal_mode = true (here, or already on the cluster)."
  type        = bool
  nullable    = false
  default     = true
}

variable "install_fedapim" {
  description = "Install the Federated API Management subsystem (FederatedAPIManagementCluster). Needs analytics with federated_api_management_mode = true."
  type        = bool
  nullable    = false
  default     = true
}

variable "install_nanogateway" {
  description = "Install the DataPower Nano Gateway subsystem (NanoGatewayCluster). Off by default: needs the 12.1.1.4 release files (nanogateway.release_files_dir) and wildcard routes."
  type        = bool
  nullable    = false
  default     = false
}

variable "install_post_install" {
  description = "Run the post-install configuration (modules/post-install) after the subsystems: SMTP mail server, and registration of analytics, gateway, portal and nano gateway in Cloud Manager. Settings in post_install."
  type        = bool
  nullable    = false
  default     = false
}

variable "install_fedapim_post_install" {
  description = "Connect Federated API Management to Cloud Manager (API control plane settings) after the subsystems and post_install. Settings in fedapim_post_install."
  type        = bool
  nullable    = false
  default     = false
}

##############################################################################
# Shared by every subsystem
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig file for the target OCP cluster. Used by the providers and the check/wait scripts. A leading ~ is expanded."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

variable "entitlement_key" {
  description = "IBM Entitlement Key for the ibm-entitlement-key pull secret (and the Nano Gateway operator namespace). Only needed when the secret doesn't exist yet. Prefer TF_VAR_entitlement_key."
  type        = string
  nullable    = false
  sensitive   = true
  default     = ""
}

variable "namespace" {
  description = "The single namespace for the operators and every subsystem."
  type        = string
  nullable    = false
  default     = "apic"
}

variable "create_namespace" {
  description = "Create the namespace if it doesn't exist. A namespace this module didn't create is never modified or deleted."
  type        = bool
  nullable    = false
  default     = true
}

variable "operators" {
  description = "Operator settings (install auto/always/never, catalog URLs, channels, approval, waits). See modules/operators/variables.tf. install_datapower defaults to install_apigateway."
  type        = any
  nullable    = false
  default     = {}
}

variable "apic_version" {
  description = "API Connect version for every CR (operator 8.4.0 = 12.1.1.4). A component can override it in its settings object."
  type        = string
  nullable    = false
  default     = "12.1.1.4"
}

variable "license_accept" {
  description = "Set to true to accept the IBM API Connect license terms."
  type        = bool
  nullable    = false
  default     = true
}

variable "license" {
  description = "License ID for every CR: L-JPYS-XJV9ZL (IBM Integration Software - API Calls 16.2.1) or L-PXLC-N7T9RW (API Connect Enterprise 12.1.1)."
  type        = string
  nullable    = false
  default     = "L-JPYS-XJV9ZL"
}

variable "license_use" {
  description = "production or nonproduction."
  type        = string
  nullable    = false
  default     = "nonproduction"

  validation {
    condition     = contains(["production", "nonproduction"], var.license_use)
    error_message = "license_use must be 'production' or 'nonproduction'."
  }
}

variable "license_metric" {
  description = "Optional license metric (e.g. VIRTUAL_PROCESSOR_CORE). Null leaves the operator default."
  type        = string
  default     = null
}

variable "cp4i" {
  description = "Value of the apiconnect-operator/cp4i annotation on every CR."
  type        = bool
  nullable    = false
  default     = false
}

##############################################################################
# Per-subsystem settings
# Any variable of the matching module (modules/<name>/variables.tf) can be set
# here, e.g. { profile = "n3xc4.m16", storage_class = "ocs-storagecluster-ceph-rbd" }.
# Omitted keys use the module default. apic_version, license, license_use,
# license_metric and cp4i can be overridden per subsystem too.
##############################################################################

variable "management" {
  description = "Settings for modules/management (instance_name, profile, storage_class, spec_overrides, wait_retries, ...)."
  type        = any
  nullable    = false
  default     = {}
}

variable "apigateway" {
  description = "Settings for modules/apigateway (instance_name, profile, admin_password, token_management_*, storage_class, ...)."
  type        = any
  nullable    = false
  default     = {}
}

variable "analytics" {
  description = "Settings for modules/analytics (instance_name, profile, analytics_mode, devportal_mode, federated_api_management_mode, storage_class, storage_size, ...)."
  type        = any
  nullable    = false
  default     = {}
}

variable "devportal" {
  description = "Settings for modules/devportal (instance_name, profile, admin_password, is_standalone, analytics_name, ...)."
  type        = any
  nullable    = false
  default     = {}
}

variable "fedapim" {
  description = "Settings for modules/fedapim (instance_name, profile, analytics_name, ...)."
  type        = any
  nullable    = false
  default     = {}
}

variable "nanogateway" {
  description = "Settings for modules/nanogateway (release_files_dir, enable_wildcard_routes, redis_hosts, nano_operator_install, valkey_operator_install, gateway_domain, ...)."
  type        = any
  nullable    = false
  default     = {}
}

variable "post_install" {
  description = "Settings for modules/post-install (steps, admin_password, smtp = { host, port, username, password, tls_client_profile, sender_name, sender_email }, service_names, nano_api_endpoint_base, link_analytics, fedapim = { enabled, heartbeat_interval, metrics_sync_interval, runtime_name }, rerun)."
  type        = any
  nullable    = false
  default     = {}
}

variable "fedapim_post_install" {
  description = <<-EOT
    Settings for the API control plane (Federated API Management) step. Login keys
    (admin_password, admin_user, admin_realm, availability_zone, insecure) default to post_install's.
      authentication_type    mTLS (default): the FederatedAPIManagementCluster in this namespace
                             apikey: IBM SaaS API Control Plane (endpoint, instance_id, api_key)
      endpoint, ui_endpoint  apikey only: control plane URLs (ui_endpoint defaults to endpoint)
      instance_id, api_key   apikey only (api_key: prefer a secret tfvars file)
      tls_client_profile     default: control-plane-api-admin-client-default (mTLS), tls-client-profile-default (apikey)
      enabled, heartbeat_interval, metrics_sync_interval (60), runtime_name, rerun
  EOT
  type        = any
  nullable    = false
  default     = {}
  sensitive   = true
}

##############################################################################
# Root module ordering
##############################################################################

variable "wait_for" {
  description = "Used by the root module (../main.tf) to install API Connect after other modules: any value; the operators (and so every subsystem) wait for it. Leave null when applying this folder on its own."
  type        = any
  default     = null
}
