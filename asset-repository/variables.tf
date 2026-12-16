##############################################################################
# Connection
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig for the target OCP cluster. Used by the providers and the wait scripts."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

##############################################################################
# Namespace
##############################################################################

variable "namespace" {
  description = "Namespace for the Automation assets operator and instance. Usually the CP4I namespace where Platform UI runs."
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
  description = "Manage the namespace with this module (an existing one is adopted). Set to false when another module, such as ../platform-ui, owns it."
  type        = bool
  nullable    = false
  default     = true
}

variable "create_operator_group" {
  description = "Create an OperatorGroup. Set to false when the namespace already has one, e.g. integration-og from ../platform-ui. OLM allows only one per namespace."
  type        = bool
  nullable    = false
  default     = true
}

variable "require_platform_ui" {
  description = "Fail early unless a PlatformNavigator (Platform UI) instance exists in the namespace."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# IBM Entitlement Key
##############################################################################

variable "entitlement_key" {
  description = "IBM Entitlement Key. If set, the ibm-entitlement-key pull secret is created or updated in the namespace. Leave null if the secret already exists. Set it with TF_VAR_entitlement_key."
  type        = string
  default     = null
  sensitive   = true
}

##############################################################################
# 1. Catalog
##############################################################################

variable "catalog_sources_url" {
  description = "URL of the ibm-integration-asset-repository CASE catalog source YAML. CASE 2.1.4 is operator 2.1.4 / Automation assets 4.4.4 (CP4I 16.2.1)."
  type        = string
  nullable    = false
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-integration-asset-repository/2.1.4/OLM/catalog-sources-linux-amd64.yaml"
}

variable "catalog_source_name" {
  description = "Optional override for the CatalogSource name. Null means read it from the YAML."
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
# 3. Subscription
##############################################################################

variable "channel" {
  description = "OLM channel for ibm-integration-asset-repository. CP4I 16.2.1 uses v2.1."
  type        = string
  nullable    = false
  default     = "v2.1"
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
# 4. AssetRepository instance
##############################################################################

variable "instance_name" {
  description = "Name of the AssetRepository CR."
  type        = string
  nullable    = false
  default     = "assets"
}

variable "ar_version" {
  description = "AssetRepository spec.version. Use 4.4 (the operator picks the latest 4.4.x, i.e. 4.4.4 for CP4I 16.2.1) or an exact 4.4.x."
  type        = string
  nullable    = false
  default     = "4.4"
}

variable "license_accept" {
  description = "Set to true to accept the license terms."
  type        = bool
  nullable    = false
  default     = true

  validation {
    condition     = var.license_accept
    error_message = "You must accept the license (license_accept = true)."
  }
}

variable "license" {
  description = "License ID. For 16.2.1 use L-VCNK-GTT2F3 or L-DPTV-SYNAFJ (the operator also accepts the 16.2.0 IDs L-VEMB-RABZSN / L-UHEB-WGGTYF)."
  type        = string
  nullable    = false
  default     = "L-VCNK-GTT2F3"

  validation {
    condition     = contains(["L-VCNK-GTT2F3", "L-DPTV-SYNAFJ", "L-VEMB-RABZSN", "L-UHEB-WGGTYF"], var.license)
    error_message = "license must be one of L-VCNK-GTT2F3, L-DPTV-SYNAFJ, L-VEMB-RABZSN, L-UHEB-WGGTYF (the values the AssetRepository webhook accepts)."
  }
}

variable "asset_data_storage_class" {
  description = "StorageClass for the asset data volume. Must be file storage with ReadWriteMany (RWX), e.g. ocs-storagecluster-cephfs."
  type        = string
  nullable    = false
  default     = "ocs-storagecluster-cephfs"
}

variable "asset_data_storage_size" {
  description = "Size of the asset data volume (e.g. 2Gi). Null means the operator default."
  type        = string
  default     = null
}

variable "couch_storage_class" {
  description = "StorageClass for the CouchDB volume. Must be block storage with ReadWriteOnce (RWO), e.g. ocs-storagecluster-ceph-rbd."
  type        = string
  nullable    = false
  default     = "ocs-storagecluster-ceph-rbd"
}

variable "couch_storage_size" {
  description = "Size of the CouchDB volume (e.g. 10Gi). Null means the operator default."
  type        = string
  default     = null
}

variable "ar_wait_retries" {
  description = "Number of 30-second retries to wait for the AssetRepository to become Ready."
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
