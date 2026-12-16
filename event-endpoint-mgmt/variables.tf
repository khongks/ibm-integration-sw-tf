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
  description = "IBM Entitlement Key for the ibm-entitlement-key pull secret (the manager and gateway images are on cp.icr.io). Only needed if the secret doesn't exist in the namespace yet. Prefer TF_VAR_entitlement_key."
  type        = string
  nullable    = false
  sensitive   = true
  default     = ""
}

variable "create_pull_secret" {
  description = "Create the ibm-entitlement-key pull secret when it's missing. The root module sets false when another module in the same apply creates it in this namespace."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 0. Checks
##############################################################################

variable "operator_install" {
  description = <<-EOT
    Whether this module installs the Event Endpoint Management operator:
      auto    install it unless an ibm-eventendpointmanagement CSV already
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
  description = "Fail the plan if cert-manager isn't running. The EEM operator creates its certificates with cert-manager (../cert-manager)."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 1. Operator catalog (used only when installing the operator)
##############################################################################

variable "catalog_sources_url" {
  description = "URL of the ibm-eventendpointmanagement CASE catalog source YAML. CASE 11.9.1 = operator 11.9.1 (channel v11.9), which accepts the IBM Integration Software 16.2.1 license L-VCNK-GTT2F3."
  type        = string
  nullable    = false
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-eventendpointmanagement/11.9.1/OLM/catalog-sources.yaml"
}

variable "catalog_source_name" {
  description = "CatalogSource to wait for and subscribe from. null = read it from the catalog-sources YAML (ibm-eventendpointmanagement-catalog)."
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
# 2. Namespace and OperatorGroup
##############################################################################

variable "namespace" {
  description = "Namespace for the EventEndpointManagement and EventGateway instances (and the operator when namespace-scoped)."
  type        = string
  nullable    = false
  default     = "eem"
}

variable "operator_namespace" {
  description = "Namespace of the operator Subscription. null = namespace (namespace-scoped, with an OperatorGroup in namespace). \"openshift-operators\" = cluster-scoped: the operator watches all namespaces and no OperatorGroup is created."
  type        = string
  default     = null
}

variable "create_namespace" {
  description = "Create the namespace when it's missing. Set to false when another module owns it (e.g. the Platform UI namespace)."
  type        = bool
  nullable    = false
  default     = true
}

variable "create_operator_group" {
  description = "Create an OperatorGroup in the namespace when it has none. Ignored when cluster-scoped (OLM allows one per namespace)."
  type        = bool
  nullable    = false
  default     = true
}

##############################################################################
# 3. Subscription
##############################################################################

variable "channel" {
  description = "OLM channel for ibm-eventendpointmanagement (v11.9 for CASE 11.9.x)."
  type        = string
  nullable    = false
  default     = "v11.9"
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
# 4. License (manager and gateway)
##############################################################################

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
  description = "License ID. L-VCNK-GTT2F3 = IBM Integration Software 16.2.1 (use CloudPakForIntegration*). For standalone Event Automation use L-CYBH-K48BZQ with EventAutomation*."
  type        = string
  nullable    = false
  default     = "L-VCNK-GTT2F3"
}

variable "license_use" {
  description = "License use: CloudPakForIntegrationNonProduction | CloudPakForIntegrationProduction | CloudPakForIntegrationDevelopment, or EventAutomation* with an Event Automation license."
  type        = string
  nullable    = false
  default     = "CloudPakForIntegrationNonProduction"

  validation {
    condition = contains([
      "CloudPakForIntegrationNonProduction", "CloudPakForIntegrationProduction", "CloudPakForIntegrationDevelopment",
      "EventAutomationNonProduction", "EventAutomationProduction", "EventAutomationDevelopment",
    ], var.license_use)
    error_message = "license_use must be CloudPakForIntegration{NonProduction,Production,Development} or EventAutomation{NonProduction,Production,Development}."
  }
}

variable "license_metric" {
  description = "License metric."
  type        = string
  nullable    = false
  default     = "VIRTUAL_PROCESSOR_CORE"
}

##############################################################################
# 5. EventEndpointManagement (manager)
##############################################################################

variable "instance_name" {
  description = "Name of the EventEndpointManagement CR."
  type        = string
  nullable    = false
  default     = "eem"
}

variable "auth_type" {
  description = <<-EOT
    Manager login (spec.manager.authConfig.authType):
      INTEGRATION_KEYCLOAK  the Platform UI Keycloak (the IBM Integration operator must watch this namespace)
      LOCAL                 users in the <instance>-ibm-eem-user-credentials / -user-roles secrets
      OIDC                  your own provider: set oidc
    null = INTEGRATION_KEYCLOAK when the Platform UI Keycloak CRD is on the cluster and license_use is CloudPakForIntegration*, else LOCAL.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.auth_type == null || contains(["INTEGRATION_KEYCLOAK", "LOCAL", "OIDC"], coalesce(var.auth_type, "LOCAL"))
    error_message = "auth_type must be INTEGRATION_KEYCLOAK, LOCAL or OIDC (or null for automatic)."
  }
}

variable "oidc" {
  description = "auth_type = OIDC: spec.manager.authConfig.oidcConfig, e.g. { site = \"https://idp/realms/x\", secretName = \"eem-oidc\", clientIDKey = \"client-id\", clientSecretKey = \"client-secret\", discovery = true }."
  type        = any
  default     = null
}

variable "storage_type" {
  description = "Manager storage: persistent-claim or ephemeral (data is lost when the pod restarts)."
  type        = string
  nullable    = false
  default     = "persistent-claim"

  validation {
    condition     = contains(["persistent-claim", "ephemeral"], var.storage_type)
    error_message = "storage_type must be 'persistent-claim' or 'ephemeral'."
  }
}

variable "storage_class" {
  description = "StorageClass for the manager volume (persistent-claim). Block storage with ReadWriteOnce, e.g. ocs-storagecluster-ceph-rbd."
  type        = string
  nullable    = false
  default     = "ocs-storagecluster-ceph-rbd"
}

variable "storage_size" {
  description = "Size of the manager volume, e.g. 2Gi. null = the operator default (500Mi)."
  type        = string
  default     = null
}

variable "manager_overrides" {
  description = "Extra spec.manager fields merged over the generated ones (a key replaces the whole generated block), e.g. { apic = {...}, tls = {...}, template = {...} }. See: oc explain eventendpointmanagement.spec.manager"
  type        = any
  nullable    = false
  default     = {}
}

variable "eem_wait_retries" {
  description = "Number of 30-second retries to wait for the manager to become Running."
  type        = number
  nullable    = false
  default     = 40
}

##############################################################################
# 6. EventGateway
##############################################################################

variable "install_gateway" {
  description = "Create an EventGateway that registers with the manager (operator-managed: label events.ibm.com/manager, no API key needed)."
  type        = bool
  nullable    = false
  default     = true
}

variable "gateway_name" {
  description = "Name of the EventGateway CR."
  type        = string
  nullable    = false
  default     = "eem-gw"
}

variable "gateway_group" {
  description = "Gateway group name (spec.gatewayGroupName), shown in the EEM UI; Kafka topics are published to gateway groups."
  type        = string
  nullable    = false
  default     = "egw-group"
}

variable "gateway_id" {
  description = "Gateway ID within the group (spec.gatewayID)."
  type        = string
  nullable    = false
  default     = "egw-1"
}

variable "gateway_replicas" {
  description = "Gateway replicas. null = the operator default."
  type        = number
  default     = null
}

variable "gateway_max_kafka_brokers" {
  description = "Most Kafka brokers the gateway can connect to (1-50; one route each). null = the operator default (20)."
  type        = number
  default     = null
}

variable "gateway_overrides" {
  description = "Extra EventGateway spec fields merged over the generated ones (a key replaces the whole generated block), e.g. { listeners = [...], template = {...} }. See: oc explain eventgateway.spec"
  type        = any
  nullable    = false
  default     = {}
}

variable "gateway_wait_retries" {
  description = "Number of 30-second retries to wait for the gateway to become Running."
  type        = number
  nullable    = false
  default     = 30
}

##############################################################################
# 7. Post-install: API Connect integration (optional)
##############################################################################

variable "apic_integration" {
  description = <<-EOT
    Register this Event Manager in API Connect as an Event Gateway Service, after the
    manager and gateway are Running (the eventgateway step of
    ../api-connect/modules/post-install/configure-apic.sh). It sets spec.manager.apic.jwks
    and trusts the APIC ingress CA (secret apim-cpd), then creates the truststore, TLS
    client profile and gateway service in Cloud Manager.
      enabled            false (default) = skip
      apic_namespace     API Connect namespace (apic)
      admin_password     Cloud Manager admin password; null = <mgmt>-admin-secret (the
                         INITIAL password). Prefer TF_VAR_... or a secret tfvars file.
      admin_user / admin_realm / availability_zone / insecure   Cloud Manager login
      service_name       gateway service name in Cloud Manager (event-gateway-service)
      mtls               also require mTLS from API Connect (JWT is always on)
      client_subject_dn  mTLS: null = the subject of <instance>-ibm-eem-manager tls.crt
      apic_ca_secret     APIC CA secret (key ca.crt); null = *-ingress-ca in apic_namespace
      jwks_url           null = the ManagementCluster status jwksUrl
      rerun              change to run the step again
  EOT
  type = object({
    enabled           = optional(bool, false)
    apic_namespace    = optional(string, "apic")
    admin_password    = optional(string)
    admin_user        = optional(string, "admin")
    admin_realm       = optional(string, "admin/default-idp-1")
    availability_zone = optional(string, "availability-zone-default")
    insecure          = optional(bool, true)
    service_name      = optional(string, "event-gateway-service")
    mtls              = optional(bool, false)
    client_subject_dn = optional(string)
    apic_ca_secret    = optional(string)
    jwks_url          = optional(string)
    rerun             = optional(string, "")
  })
  nullable  = false
  default   = {}
  sensitive = true # admin_password
}

variable "apic_wait_for" {
  description = "Used by the root module: the API Connect install, so the integration runs after it. Any value; leave null when applying this folder on its own."
  type        = any
  default     = null
}

##############################################################################
# Root module ordering
##############################################################################

variable "wait_for" {
  description = "Used by the root module (../main.tf) to install this module after others: any value; every resource waits for it. Leave null when applying this folder on its own."
  type        = any
  default     = null
}
