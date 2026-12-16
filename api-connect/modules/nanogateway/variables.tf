##############################################################################
# Connection
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig file for the target OCP cluster. Used by the providers and the check/wait scripts. A leading ~ is expanded."
  nullable    = false
  type        = string
  default     = "~/.kube/config"
}

##############################################################################
# IBM Entitlement Key
##############################################################################

variable "entitlement_key" {
  description = "IBM Entitlement Key used to create the ibm-entitlement-key pull secret. Only needed when that secret doesn't exist in the namespace yet. Prefer setting it with TF_VAR_entitlement_key."
  nullable    = false
  type        = string
  sensitive   = true
  default     = ""
}

##############################################################################
# 1-3. Namespace and operators (shared by all API Connect components)
##############################################################################

variable "namespace" {
  description = "The single namespace for the operators and every API Connect component. Use the same value in all the api-connect modules."
  nullable    = false
  type        = string
  default     = "apic"
}

variable "create_namespace" {
  description = "Create the namespace if it doesn't exist. A namespace this module didn't create is never modified or deleted."
  nullable    = false
  type        = bool
  default     = true
}

variable "operators" {
  description = <<-EOT
    Operator settings. Every attribute is optional:
      install                      auto (default) | always | never
                                   auto: install an operator only if no Deployment of it
                                   exists anywhere on the cluster
      install_datapower            true    DataPower operator (needed by apigateway)
      install_common_services      true    IBM Cloud Pak foundational services operator
      apic_catalog_url             CASE ibm-apiconnect 8.4.0 (operator 8.4.0 = API Connect 12.1.1.4)
      apic_channel                 v8.4
      datapower_catalog_url        CASE ibm-datapower-operator 1.18.8
      datapower_channel            v1.18-sc2
      common_services_catalog_url  CASE ibm-cp-common-services 4.19.4
      common_services_channel      v4.19
      create_operator_group        true    skipped anyway if the namespace has one
      install_plan_approval        Automatic | Manual
      catalog_wait_retries         20 (15 s each)
      csv_wait_retries             40 (30 s each)
  EOT
  nullable    = false
  type        = any
  default     = {}
}

##############################################################################
# 4. Subsystem instance
##############################################################################

variable "instance_name" {
  description = "Name of the NanoGatewayCluster CR."
  nullable    = false
  type        = string
  default     = "ngw"
}

variable "apic_version" {
  description = "API Connect version for spec.version. Must be supported by the installed operator (operator 8.4.0 = 12.1.1.4)."
  nullable    = false
  type        = string
  default     = "12.1.1.4"
}

variable "profile" {
  description = "Deployment profile (nAxcB.mC = replicas, cores, memory GB). Allowed: n1xc2.m4."
  nullable    = false
  type        = string
  default     = "n1xc2.m4"

  validation {
    condition     = contains(["n1xc2.m4"], var.profile)
    error_message = "profile must be one of: n1xc2.m4."
  }
}

variable "license_accept" {
  description = "Set to true to accept the IBM API Connect license terms."
  nullable    = false
  type        = bool
  default     = true

  validation {
    condition     = var.license_accept
    error_message = "You must accept the license (license_accept = true)."
  }
}

variable "license" {
  description = <<-EOT
    API Connect license ID (12.1.1.0 and later):
      L-JPYS-XJV9ZL  IBM Integration Software - API Calls 16.2.1
      L-PXLC-N7T9RW  IBM API Connect Enterprise V12.1.1.0+
      L-CXFF-XRSP3J  IBM webMethods API Management 12.1
    See https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=installing-api-connect-licenses
  EOT
  nullable    = false
  type        = string
  default     = "L-JPYS-XJV9ZL"
}

variable "license_use" {
  description = "License use: production or nonproduction."
  nullable    = false
  type        = string
  default     = "nonproduction"

  validation {
    condition     = contains(["production", "nonproduction"], var.license_use)
    error_message = "license_use must be 'production' or 'nonproduction' (API Connect uses lowercase values)."
  }
}

variable "license_metric" {
  description = "Optional license metric, e.g. PROCESSOR_VALUE_UNIT, VIRTUAL_PROCESSOR_CORE or MONTHLY_API_CALL (Hybrid Entitlement only). Null leaves the operator default."
  type        = string
  default     = null
}

variable "cp4i" {
  description = "Value of the apiconnect-operator/cp4i annotation. true integrates the subsystem with IBM Integration Software (Platform UI / Keycloak)."
  nullable    = false
  type        = bool
  default     = false
}

variable "spec_overrides" {
  description = "Extra top-level spec fields merged over the generated spec, for settings this module doesn't expose (e.g. explicit endpoints, customCertificates, template)."
  nullable    = false
  type        = any
  default     = {}
}

variable "wait_retries" {
  description = "Number of 30-second polls for the CR to become Ready."
  nullable    = false
  type        = number
  default     = 40
}

variable "image_registry" {
  description = "spec.imageRegistry for the API Connect nano images: cp.icr.io/cp/apic online, or your mirror. (datapower-nano-management/runtime always come from cp.icr.io/cp/datapower.)"
  nullable    = false
  type        = string
  default     = "cp.icr.io/cp/apic"
}

variable "gateway_domain" {
  description = "Wildcard domain for API invocation routes (spec.gatewayDomain). Null uses nanogw.<cluster apps domain>."
  type        = string
  default     = null
}

variable "enable_wildcard_routes" {
  description = "Patch the default IngressController to wildcardPolicy: WildcardsAllowed if it isn't already. This affects every route on the cluster, so it's off by default."
  nullable    = false
  type        = bool
  default     = false
}

##############################################################################
# Release files (IBM Fix Central: API Connect 12.1.1.4 release_files.zip)
##############################################################################

variable "release_files_dir" {
  description = "Folder with the extracted 12.1.1.4 release_files: ibm-nanogw-crds.yaml, ibm-nanogw.yaml, valkey-crds.yaml, valkey-operator.yaml, valkey_standalone_cr.yaml. Only the files for the parts that get installed are read."
  nullable    = false
  type        = string
  default     = "./release_files"
}

variable "nano_image_registry" {
  description = "Registry substituted for REPLACE-DOCKER-REGISTRY in the Nano Gateway and Valkey operator manifests."
  nullable    = false
  type        = string
  default     = "cp.icr.io/cp/datapower"
}

variable "nano_operator_install" {
  description = "auto (install the DataPower Nano Gateway operator unless a datapower-nano-operator Deployment exists anywhere), always, or never."
  nullable    = false
  type        = string
  default     = "auto"

  validation {
    condition     = contains(["auto", "always", "never"], var.nano_operator_install)
    error_message = "nano_operator_install must be 'auto', 'always' or 'never'."
  }
}

variable "nano_operator_namespace" {
  description = "Namespace for the DataPower Nano Gateway operator."
  nullable    = false
  type        = string
  default     = "datapower-nano-system"
}

##############################################################################
# Redis / Valkey
##############################################################################

variable "redis_hosts" {
  description = "Your own Redis 7+ compatible hosts. Leave empty (default) to deploy a standalone Valkey in the namespace."
  nullable    = false
  type        = list(string)
  default     = []
}

variable "redis_port" {
  description = "Redis port."
  nullable    = false
  type        = number
  default     = 6379
}

variable "redis_credential_secret" {
  description = "Secret with username/password keys for Redis. Created when Valkey is deployed by this module."
  nullable    = false
  type        = string
  default     = "valkey-secret"
}

variable "redis_tls_secret" {
  description = "Secret with ca.crt/tls.crt/tls.key for Redis TLS. Issued by cert-manager when Valkey is deployed by this module."
  nullable    = false
  type        = string
  default     = "valkey-tls"
}

variable "valkey_operator_install" {
  description = "auto (install the Valkey operator unless a valkey-operator Deployment exists anywhere), always, or never."
  nullable    = false
  type        = string
  default     = "auto"

  validation {
    condition     = contains(["auto", "always", "never"], var.valkey_operator_install)
    error_message = "valkey_operator_install must be 'auto', 'always' or 'never'."
  }
}

variable "valkey_storage_size" {
  description = "Turn on Valkey persistence with a PVC of this size (e.g. 10Gi). Null (default) keeps it off, as IBM recommends unless you tune it."
  type        = string
  default     = null
}

variable "storage_class" {
  description = "StorageClass for the Valkey PVC (RWO; NFS and local storage are not supported). Null uses the cluster default."
  type        = string
  default     = null
}

##############################################################################
# Set by the api-connect root module (leave the defaults when used alone)
##############################################################################

variable "operators_enabled" {
  description = "Call ../operators from this module. The api-connect root module sets false and installs the operators once itself."
  type        = bool
  default     = true
}

variable "upstream" {
  description = "Anything this subsystem must wait for (e.g. operator readiness from the root module). Only used for ordering."
  type        = any
  default     = null
}
