variable "kubeconfig_path" {
  description = "Path to the kubeconfig file for the target OCP cluster. A leading ~ is expanded."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

variable "namespace" {
  description = "Namespace of the API Connect subsystems. Endpoints are read from their CRs here."
  type        = string
  nullable    = false
  default     = "apic"
}

variable "steps" {
  description = "Steps to run, in order: mail, analytics, gateway, portal, nanogateway, fedapim, eventgateway (the last two not in the default). A subsystem that isn't installed is skipped."
  type        = list(string)
  nullable    = false
  default     = ["mail", "analytics", "gateway", "portal", "nanogateway"]

  validation {
    condition     = alltrue([for s in var.steps : contains(["mail", "analytics", "gateway", "portal", "nanogateway", "fedapim", "eventgateway"], s)])
    error_message = "steps may only contain mail, analytics, gateway, portal, nanogateway, fedapim, eventgateway."
  }
}

variable "admin_password" {
  description = "Cloud Manager admin password. Null reads <mgmt>-admin-secret, which keeps the INITIAL password: set this once it was changed at first login. Prefer TF_VAR_... or a secret tfvars file."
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
  description = "Availability zone the services are registered in."
  type        = string
  nullable    = false
  default     = "availability-zone-default"
}

variable "insecure" {
  description = "Skip TLS verification of the platform API (its certificate is usually issued by the cluster CA)."
  type        = bool
  nullable    = false
  default     = true
}

variable "smtp" {
  description = <<-EOT
    Mail server for Cloud Manager notifications. The mail step is skipped when host or sender_email is empty.
      name               smtp-server
      host               (required)
      port               25
      username/password  (optional)
      tls_client_profile e.g. tls-client-profile-default, for TLS/STARTTLS servers
      sender_name        API Connect
      sender_email       (required)
  EOT
  type = object({
    name               = optional(string, "smtp-server")
    host               = optional(string, "")
    port               = optional(number, 25)
    username           = optional(string, "")
    password           = optional(string, "")
    tls_client_profile = optional(string, "")
    sender_name        = optional(string, "API Connect")
    sender_email       = optional(string, "")
  })
  nullable  = false
  default   = {}
  sensitive = true
}

variable "service_names" {
  description = "Names of the registered services."
  type = object({
    analytics   = optional(string, "analytics-service")
    gateway     = optional(string, "gateway-service")
    portal      = optional(string, "portal-service")
    nanogateway = optional(string, "nano-gateway-service")
  })
  nullable = false
  default  = {}
}

variable "nano_api_endpoint_base" {
  description = "API invocation base URL of the Nano Gateway. Null uses https://api.<spec.gatewayDomain>."
  type        = string
  default     = null
}

variable "link_analytics" {
  description = "Associate the gateways with the analytics service."
  type        = bool
  nullable    = false
  default     = true
}

variable "fedapim" {
  description = <<-EOT
    Step fedapim: Cloud Manager API control plane settings (Federated API Management).
      authentication_type    mTLS    FederatedAPIManagementCluster in this namespace (default):
                                     its adminEndpoint/uiEndpoint, client profile
                                     control-plane-api-admin-client-default; no credentials
                             apikey  IBM SaaS API Control Plane: needs endpoint, instance_id, api_key
      endpoint               apikey: control plane URL
      ui_endpoint            apikey: control plane UI URL (default: endpoint)
      instance_id            apikey: SaaS service instance id
      api_key                apikey: SaaS API key (secret; prefer TF_VAR_...)
      tls_client_profile     default: control-plane-api-admin-client-default (mTLS),
                             tls-client-profile-default (apikey)
      enabled                false switches the connection off
      heartbeat_interval     seconds, 0-86400
      metrics_sync_interval  seconds, 0-86400
      runtime_name           name of this API Connect in FAM; null keeps the current one (default: cloud name)
  EOT
  type = object({
    authentication_type   = optional(string, "mTLS")
    endpoint              = optional(string)
    ui_endpoint           = optional(string)
    instance_id           = optional(string)
    api_key               = optional(string)
    tls_client_profile    = optional(string)
    enabled               = optional(bool, true)
    heartbeat_interval    = optional(number, 60)
    metrics_sync_interval = optional(number, 60)
    runtime_name          = optional(string)
  })
  nullable  = false
  default   = {}
  sensitive = true # api_key

  validation {
    condition     = contains(["mTLS", "apikey"], var.fedapim.authentication_type)
    error_message = "fedapim.authentication_type must be mTLS or apikey."
  }
  validation {
    condition     = var.fedapim.authentication_type != "apikey" || (try(length(var.fedapim.endpoint), 0) > 0 && try(length(var.fedapim.instance_id), 0) > 0 && try(length(var.fedapim.api_key), 0) > 0)
    error_message = "fedapim.authentication_type = apikey needs endpoint, instance_id and api_key."
  }
  validation {
    condition     = var.fedapim.heartbeat_interval >= 0 && var.fedapim.heartbeat_interval <= 86400 && var.fedapim.metrics_sync_interval >= 0 && var.fedapim.metrics_sync_interval <= 86400
    error_message = "fedapim intervals must be 0-86400 seconds."
  }
}

variable "eventgateway" {
  description = <<-EOT
    Step eventgateway: Event Endpoint Management as an Event Gateway Service.
      namespace          EventEndpointManagement + EventGateway namespace (eem)
      instance_name      EventEndpointManagement name; null = the first one
      gateway_name       EventGateway name; null = the first one
      service_name       gateway service name in Cloud Manager (event-gateway-service)
      mtls               also require mTLS (sets clientSubjectDN; JWT is always on)
      client_subject_dn  mTLS: null = the subject of <instance>-ibm-eem-manager tls.crt
      apic_ca_secret     APIC CA secret (key ca.crt) in namespace; null = *-ingress-ca
      jwks_url           null = ManagementCluster status jwksUrl
      wait_retries       x15s for the manager to be Running after the change (40)
  EOT
  type = object({
    namespace         = optional(string, "eem")
    instance_name     = optional(string)
    gateway_name      = optional(string)
    service_name      = optional(string, "event-gateway-service")
    mtls              = optional(bool, false)
    client_subject_dn = optional(string)
    apic_ca_secret    = optional(string)
    jwks_url          = optional(string)
    wait_retries      = optional(number, 40)
  })
  nullable = false
  default  = {}
}

variable "rerun" {
  description = "Change this value to force the script to run again (it also runs again when the script or the settings change)."
  type        = string
  nullable    = false
  default     = ""
}

variable "upstream" {
  description = "Ordering hook: any value; the script runs after it is known (e.g. the subsystems' readiness)."
  type        = any
  default     = null
}
