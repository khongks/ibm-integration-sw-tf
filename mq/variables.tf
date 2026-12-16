##############################################################################
# Connection
##############################################################################

##############################################################################
# IBM Entitlement Key
##############################################################################

variable "entitlement_key" {
  description = "IBM Entitlement Key used to create the ibm-entitlement-key image pull secret. Obtain yours from https://myibm.ibm.com/products-services/containerlibrary"
  type        = string
  sensitive   = true
}


variable "kubeconfig_path" {
  description = "Absolute path to the kubeconfig file for the target OCP cluster."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

##############################################################################
# 2. Namespace
##############################################################################

variable "namespace" {
  description = "Namespace in which the IBM MQ operator and QueueManager instance will be installed."
  type        = string
  nullable    = false
  default     = "ibm-mq"
}

variable "operator_namespace" {
  description = "Namespace of the operator Subscription. null = namespace (namespace-scoped, with an OperatorGroup in namespace). \"openshift-operators\" = cluster-scoped: the operator watches all namespaces and no OperatorGroup is created."
  type        = string
  default     = null
}

variable "create_namespace" {
  description = "Create the namespace. Set to false when another module owns it (e.g. the Platform UI namespace in namespace-scoped IBM Integration mode)."
  type        = bool
  nullable    = false
  default     = true
}

variable "create_operator_group" {
  description = "Create an OperatorGroup in the namespace. Set to false when the namespace already has one (OLM allows one per namespace). Ignored when cluster-scoped."
  type        = bool
  nullable    = false
  default     = true
}

variable "create_pull_secret" {
  description = "Create the ibm-entitlement-key pull secret. Set to false when another module owns it."
  type        = bool
  nullable    = false
  default     = true
}

variable "mq_agent" {
  description = "Optional connection to an IBM MQ agent: its route URL, its API key, and the Secret in this namespace with mq-agent-ca.crt and mq-agent.crt for the queue manager to trust. null = no agent."
  type = object({
    hostname     = string
    api_key      = string
    trust_secret = optional(string, "mq-agent-secret")
  })
  sensitive = true
  default   = null
}

variable "web_console_auth" {
  description = "MQ web console login: manual (the admin user in mqwebuser.xml, password mq_admin_password) or integration-keycloak (the Platform UI Keycloak; the IBM Integration operator must watch this namespace, i.e. cluster-scoped or the Platform UI namespace)."
  type        = string
  nullable    = false
  default     = "manual"

  validation {
    condition     = contains(["manual", "integration-keycloak"], var.web_console_auth)
    error_message = "web_console_auth must be manual or integration-keycloak."
  }
}

##############################################################################
# 1. IBM Operator Catalog
##############################################################################

variable "catalog_sources_url" {
  description = "URL of the IBM MQ operator catalog source YAML to apply. Pin to a specific CASE version tag for reproducible installs."
  type        = string
  nullable    = false
  default     = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-mq/4.1.1/OLM/catalog-sources.yaml"
}

variable "catalog_source_name" {
  description = "Name of the CatalogSource to wait for and subscribe from. null = read it from the catalog-sources YAML (ibmmq-operator-catalogsource for CASE 4.1.1)."
  type        = string
  default     = null
}

##############################################################################
# 3. Operator subscription
##############################################################################

variable "channel" {
  description = "OLM subscription channel for the ibm-mq operator (v4.1 for CASE 4.1.x, MQ 10.0.1; v4.0-sc2 for CASE 4.0.x, MQ 10.0.0)."
  type        = string
  nullable    = false
  default     = "v4.1"
}

variable "csv_wait_retries" {
  description = "Number of 30-second retries to wait for the operator CSV to reach Succeeded before creating the QueueManager CR."
  type        = number
  nullable    = false
  default     = 40
}

##############################################################################
# 4. Queue managers and their flavors (MQSC + qm.ini)
##############################################################################

variable "queue_managers" {
  description = <<-EOT
    Queue managers to create, keyed by QueueManager CR name (the QMGR name is the key uppercased).
    Default: one queue manager, qm1, with the module-level settings.

    Each one picks a flavor: a folder with config.mqsc, optional qm.ini and optional flavor.json
    ({ "vars": {...MQSC template values...}, "settings": {...defaults for the fields below...} }).
    A bare name ("ldap") is a folder under mq/flavors; anything with a "/" is a path from the working directory.
    config.mqsc and qm.ini are templates: $${instance_name}, $${qm_name}, $${namespace}, $${channel_name}
    and every key of the flavor's vars and of mqsc_vars are available.

    Precedence for each field: this map > the flavor's flavor.json settings > the module-level variable.

      queue_managers = {
        qm1    = {}                                     # flavor "default"
        qmldap = { flavor = "ldap", mqsc_vars = { ldap_password = "..." } }
        qmha   = { flavor = "nativeha", storage_size = "5Gi" }
        qmmine = { flavor = "./my-flavors/payments" }   # your own folder
      }
  EOT
  type = map(object({
    flavor            = optional(string)
    mqsc_file         = optional(string)      # replaces the flavor's config.mqsc
    ini_file          = optional(string)      # replaces the flavor's qm.ini
    mqsc_vars         = optional(map(string)) # merged over the flavor's vars
    channel_name      = optional(string)      # $${channel_name} in the templates; default <QMNAME>CHL
    sni_channels      = optional(list(string))
    client_cert       = optional(bool)
    mq_version        = optional(string)
    license           = optional(string)
    license_use       = optional(string)
    availability_type = optional(string)
    storage_class     = optional(string)
    storage_type      = optional(string)
    storage_size      = optional(string)
    e2e_monitoring    = optional(bool) # OTel tracing to end-to-end monitoring (flavor "e2em" sets it)
  }))
  nullable = false
  default  = { qm1 = {} }

  validation {
    condition     = length(var.queue_managers) > 0
    error_message = "queue_managers must list at least one queue manager (default { qm1 = {} })."
  }

  validation {
    condition     = alltrue([for k, _ in var.queue_managers : can(regex("^[a-z0-9]([a-z0-9-]{0,46}[a-z0-9])?$", k))])
    error_message = "queue_managers keys must be lowercase DNS labels (a-z, 0-9, '-'), at most 48 characters."
  }
}

variable "flavor" {
  description = "Flavor for queue managers that don't set one: a folder under mq/flavors (default, ldap, mtls, nativeha, stream, iwhi) or a path containing '/'."
  type        = string
  nullable    = false
  default     = "default"
}

##############################################################################
# 5. TLS
##############################################################################

variable "tls_org" {
  description = "Organisation name embedded in the self-signed CA and server certificate subjects."
  type        = string
  nullable    = false
  default     = "IBM MQ"
}

variable "tls_validity_hours" {
  description = "Validity period in hours for the generated TLS certificates (CA and server). Default is 3 years."
  type        = number
  nullable    = false
  default     = 26280 # 3 years
}

variable "tls_cipher_spec" {
  description = "TLS cipher spec configured on the SVRCONN channel (e.g. ANY_TLS13_OR_HIGHER, TLS_RSA_WITH_AES_256_CBC_SHA256)."
  type        = string
  nullable    = false
  default     = "ANY_TLS13_OR_HIGHER"
}

##############################################################################
# 6. QueueManager instance
##############################################################################

variable "mq_version" {
  description = "IBM MQ version string for the QueueManager spec (e.g. 10.0.1.0-r2). Must be supported by the operator from catalog_sources_url."
  type        = string
  nullable    = false
  default     = "10.0.1.0-r2"
}

variable "license" {
  description = <<-EOT
    License ID to accept for IBM MQ. Must be one of the valid IBM MQ license identifiers, e.g.:
      L-UMVX-XYNRAD  NonProduction. IBM MQ Advanced for Non-Production Environment 10.0
      L-CXDB-XTZ9J8  Production. IBM MQ Advanced 10.0
      L-VCNK-GTT2F3  IBM Integration Software 16.2.1 (operator v4.1)
      L-VEMB-RABZSN  IBM Cloud Pak for Integration 16.2.0 (operator v4.0)
    A Cloud Pak for Integration / IBM Integration license is required for web_console_auth = "integration-keycloak".
    See https://www.ibm.com/docs/en/ibm-mq/10.0?topic=operator-licensing for the full list.
  EOT
  type        = string
  nullable    = false
  default     = "L-UMVX-XYNRAD"
}

variable "license_use" {
  description = "License use: NonProduction or Production."
  type        = string
  nullable    = false
  default     = "NonProduction"

  validation {
    condition     = contains(["NonProduction", "Production"], var.license_use)
    error_message = "license_use must be 'NonProduction' or 'Production'."
  }
}

variable "availability_type" {
  description = "Queue manager availability type: SingleInstance, MultiInstance or NativeHA. Default for queue_managers entries."
  type        = string
  nullable    = false
  default     = "SingleInstance"

  validation {
    condition     = contains(["SingleInstance", "MultiInstance", "NativeHA"], var.availability_type)
    error_message = "availability_type must be 'SingleInstance', 'MultiInstance' or 'NativeHA'."
  }
}

variable "mq_admin_password" {
  description = "Password for the 'admin' user in the MQ basicRegistry (mqwebuser.xml). Use a plain-text or Liberty {xor}/{hash} encoded value."
  type        = string
  sensitive   = true
}

##############################################################################
# Storage
##############################################################################

variable "storage_class" {
  description = "StorageClass to use for the queue manager persistent volume. Must support ReadWriteOnce (RWO) for SingleInstance, or ReadWriteMany (RWX) for MultiInstance."
  type        = string
  nullable    = false
  default     = "ocs-storagecluster-ceph-rbd"
}

variable "storage_type" {
  description = "Storage type for the queue manager volume: ephemeral or persistent-claim."
  type        = string
  nullable    = false
  default     = "persistent-claim"

  validation {
    condition     = contains(["ephemeral", "persistent-claim"], var.storage_type)
    error_message = "storage_type must be 'ephemeral' or 'persistent-claim'."
  }
}

variable "storage_size" {
  description = "Size of the persistent volume claim for the queue manager data (e.g. 2Gi, 10Gi)."
  type        = string
  nullable    = false
  default     = "2Gi"
}

##############################################################################
# 7. SNI Routes
##############################################################################

variable "cluster_ingress_domain" {
  description = "OCP cluster ingress (apps) domain, e.g. apps.mycluster.example.com. Used to construct the SNI hostname for each channel route (<channel>.<qmgr>.<domain>)."
  type        = string
}

variable "sni_channels" {
  description = "SVRCONN channels that get an SNI passthrough Route, for queue managers that don't set sni_channels. null = every SVRCONN channel DEFINEd in the queue manager's MQSC."
  type        = list(string)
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

variable "queue_manager_wait_retries" {
  description = "Number of 15-second retries to wait for each QueueManager to be Running (Native HA needs longer: 3 pods and a quorum)."
  type        = number
  nullable    = false
  default     = 80
}

##############################################################################
# End-to-end monitoring (queue managers with e2e_monitoring, e.g. flavor "e2em")
##############################################################################

variable "e2e_monitoring_namespace" {
  description = "Namespace of the end-to-end monitoring instance (../e2e-monitoring)."
  type        = string
  default     = "integration"
  nullable    = false
}

variable "e2e_monitoring_instance" {
  description = "Name of the Monitoring CR."
  type        = string
  default     = "e2e-monitoring"
  nullable    = false
}

variable "e2e_otel_endpoint" {
  description = "OTel collector gRPC endpoint (https://host:port). null or \"\" = read the grpcs endpoint from the Monitoring CR status."
  type        = string
  default     = null
}

variable "e2e_token_secret" {
  description = "Secret in this namespace with the trace-client token (key token), created by ../e2e-monitoring trace_clients."
  type        = string
  default     = "e2em"
  nullable    = false
}

variable "e2e_ca_configmap" {
  description = "ConfigMap in this namespace with the OpenShift service CA (key service-ca.crt), created by ../e2e-monitoring trace_clients."
  type        = string
  default     = "e2em-ca"
  nullable    = false
}

variable "e2e_monitor_level" {
  description = "MONITOR_LEVEL of the MQ tracing exit: normal, quiet, off or debug."
  type        = string
  default     = "normal"
  nullable    = false

  validation {
    condition     = contains(["normal", "quiet", "off", "debug"], var.e2e_monitor_level)
    error_message = "e2e_monitor_level must be normal, quiet, off or debug."
  }
}

variable "e2e_dest_monitor_level_off" {
  description = "Queues not traced (IBMMQ_DEST_MONITOR_LEVEL_OFF). [] = trace all."
  type        = list(string)
  default     = ["SYSTEM.REST.REPLY.QUEUE"]
  nullable    = false
}

variable "e2e_wait_for" {
  description = "Used by the root module (../main.tf): outputs of ../e2e-monitoring, so queue managers with e2e_monitoring are created after it. Unused (null) when this folder is applied on its own."
  type        = any
  default     = null
}
