variable "kubeconfig_path" {
  description = "Path to the kubeconfig file for the target OCP cluster. A leading ~ is expanded."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

variable "namespace" {
  description = "Namespace of ManagementCluster and FederatedAPIManagementCluster."
  type        = string
  nullable    = false
  default     = "apic"
}

variable "authentication_type" {
  description = "mTLS: the FederatedAPIManagementCluster in this namespace (no credentials). apikey: IBM SaaS API Control Plane (endpoint, instance_id, api_key)."
  type        = string
  nullable    = false
  default     = "mTLS"

  validation {
    condition     = contains(["mTLS", "apikey"], var.authentication_type)
    error_message = "authentication_type must be mTLS or apikey."
  }
}

variable "endpoint" {
  description = "apikey only: API Control Plane URL."
  type        = string
  default     = null
}

variable "ui_endpoint" {
  description = "apikey only: API Control Plane UI URL. Null uses endpoint."
  type        = string
  default     = null
}

variable "instance_id" {
  description = "apikey only: SaaS service instance id."
  type        = string
  default     = null
}

variable "api_key" {
  description = "apikey only: SaaS API key. Prefer TF_VAR_api_key."
  type        = string
  default     = null
  sensitive   = true
}

variable "tls_client_profile" {
  description = "TLS client profile for the control plane endpoints. Null: control-plane-api-admin-client-default (mTLS), tls-client-profile-default (apikey)."
  type        = string
  default     = null
}

variable "enabled" {
  description = "Enable the API control plane connection. false switches it off (the settings stay)."
  type        = bool
  nullable    = false
  default     = true
}

variable "heartbeat_interval" {
  description = "Seconds between heartbeats from API Connect to FAM (0-86400)."
  type        = number
  nullable    = false
  default     = 60
}

variable "metrics_sync_interval" {
  description = "Seconds between metrics syncs from API Connect to FAM (0-86400)."
  type        = number
  nullable    = false
  default     = 60
}

variable "runtime_name" {
  description = "Name of this API Connect runtime in FAM. Null keeps the current one (default: the cloud name)."
  type        = string
  default     = null
}

variable "admin_password" {
  description = "Cloud Manager admin password. Null reads <mgmt>-admin-secret, which keeps the INITIAL password: set this once it was changed at first login. Prefer TF_VAR_admin_password."
  type        = string
  default     = null
  sensitive   = true
}

variable "admin_user" {
  description = "Cloud Manager admin user."
  type        = string
  nullable    = false
  default     = "admin"
}

variable "admin_realm" {
  description = "Cloud Manager login realm."
  type        = string
  nullable    = false
  default     = "admin/default-idp-1"
}

variable "availability_zone" {
  description = "Availability zone (checked at login)."
  type        = string
  nullable    = false
  default     = "availability-zone-default"
}

variable "insecure" {
  description = "Skip TLS verification of the platform API."
  type        = bool
  nullable    = false
  default     = true
}

variable "rerun" {
  description = "Change this value to force the script to run again."
  type        = string
  nullable    = false
  default     = ""
}
