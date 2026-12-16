##############################################################################
# Connection
##############################################################################

variable "kubeconfig_path" {
  description = "Path to the kubeconfig for the target OCP cluster. Used by the providers and the wait scripts."
  type        = string
  nullable    = false
  default     = "~/.kube/config"
}

variable "namespace" {
  description = "Namespace where the App Connect operator runs (created by ../ace-dashboard). The IntegrationRuntime goes here."
  type        = string
  nullable    = false
  default     = "ace"
}

##############################################################################
# ACE Dashboard (BAR file store)
##############################################################################

variable "dashboard_name" {
  description = "Name of the App Connect Dashboard CR that the BAR is uploaded to (created by ../ace-dashboard)."
  type        = string
  nullable    = false
  default     = "ace-dashboard"
}

variable "dashboard_namespace" {
  description = "Namespace of the Dashboard. Null means the same as namespace."
  type        = string
  default     = null
}

variable "dashboard_api_url" {
  description = "Dashboard API URL as reached from the machine running Terraform. Null means read it from the Dashboard status (adminApiUrl, the API route)."
  type        = string
  default     = null
}

variable "dashboard_api_insecure" {
  description = "Skip TLS verification when Terraform calls the Dashboard API route (for self-signed ingress certificates)."
  type        = bool
  nullable    = false
  default     = true
}

# Dashboard API login, used when the Dashboard uses Keycloak
# (spec.authentication.integrationKeycloak.enabled). The user needs the
# dashboard-admin role. A token is fetched at apply time from /api/v1/tokens.

variable "dashboard_api_username" {
  description = "Keycloak user for the Dashboard API (needs the dashboard-admin role). Null = read it from dashboard_api_credentials_secret."
  type        = string
  default     = null
}

variable "dashboard_api_password" {
  description = "Password of dashboard_api_username."
  type        = string
  sensitive   = true
  default     = null
}

variable "dashboard_api_credentials_secret" {
  description = "Secret with username and password keys, used when dashboard_api_username is null, e.g. { namespace = \"integration\", name = \"integration-admin-initial-temporary-credentials\" } (the Platform UI admin)."
  type = object({
    namespace = string
    name      = string
  })
  default = null
}

##############################################################################
# Source (defaults for every entry of var.runtimes)
##############################################################################

variable "git_url" {
  description = "Git repository containing the ACE project source."
  type        = string
  nullable    = false
  default     = "https://github.com/khongks/FlightDetails"
}

variable "git_ref" {
  description = "Branch (or tag) to build."
  type        = string
  nullable    = false
  default     = "main"
}

variable "git_commit" {
  description = "Commit SHA to build. Leave null to use the head of git_ref, which only works for github.com repos. Set it to pin or roll back a version, or for other Git hosts."
  type        = string
  default     = null

  validation {
    condition     = var.git_commit == null || can(regex("^[0-9a-f]{12,40}$", var.git_commit))
    error_message = "git_commit must be a hex commit SHA (at least 12 characters)."
  }
}

variable "git_context_dir" {
  description = "Subdirectory of the repo holding the ACE project (its .project file). Empty string means the repo root."
  type        = string
  nullable    = false
  default     = ""
}

variable "project_name" {
  description = "ACE project name, i.e. the <name> in the project's .project file. Passed to ibmint package --project, and used as the BAR name prefix."
  type        = string
  nullable    = false
  default     = "FlightDetails"
}

##############################################################################
# Local BAR build (bar_builder: default for every entry of var.runtimes)
##############################################################################

variable "bar_builder" {
  description = <<-EOT
    How the BAR is built:
      mqsicreatebar  Toolkit headless build (default). Runs the project builders, so generated
                     sources such as gen/<Project>.msgflow for REST APIs are created. Needs the
                     ACE Toolkit (tools/mqsicreatebar). Takes about a minute.
      ibmint         ibmint package (runtime only, fast). Generates nothing, so gen/ must be committed.
  EOT
  type        = string
  nullable    = false
  default     = "mqsicreatebar"

  validation {
    condition     = contains(["mqsicreatebar", "ibmint"], var.bar_builder)
    error_message = "bar_builder must be 'mqsicreatebar' or 'ibmint'."
  }
}

variable "ace_install_dir" {
  description = "Local App Connect Enterprise install, i.e. the directory containing server/bin/mqsiprofile and ibmint. macOS: /Applications/IBM App Connect Enterprise. Linux: e.g. /opt/ibm/ace-13."
  type        = string
  nullable    = false
  default     = "/Applications/IBM App Connect Enterprise"
}

##############################################################################
# IntegrationRuntime
##############################################################################

variable "runtimes" {
  description = <<-EOT
    IntegrationRuntimes to deploy, keyed by IntegrationRuntime name (lowercase DNS name,
    at most 40 characters). Each one builds its own BAR from its Git source.

    Every field is optional and defaults to the module-level variable of the same name
    (git_url, git_ref, git_commit, git_context_dir, project_name, bar_builder, ace_version,
    license, license_use, replicas, cpu_*, memory_*, enable_e2e_monitoring, e2e_span_processor).
    configurations adds your own App Connect Configurations to spec.configurations.

      runtimes = {
        flightdetails = {}                                    # module-level git_url etc.
        orders = {
          git_url         = "https://github.com/acme/ace-apps"
          git_context_dir = "orders"
          project_name    = "Orders"
          replicas        = 2
        }
      }
  EOT
  type = map(object({
    git_url               = optional(string)
    git_ref               = optional(string)
    git_commit            = optional(string)
    git_context_dir       = optional(string)
    project_name          = optional(string)
    bar_builder           = optional(string)
    ace_version           = optional(string)
    license               = optional(string)
    license_use           = optional(string)
    replicas              = optional(number)
    cpu_request           = optional(string)
    cpu_limit             = optional(string)
    memory_request        = optional(string)
    memory_limit          = optional(string)
    enable_e2e_monitoring = optional(bool)
    e2e_span_processor    = optional(string)
    configurations        = optional(list(string))
  }))
  nullable = false
  default  = { flightdetails = {} }

  validation {
    condition     = length(var.runtimes) > 0
    error_message = "runtimes must list at least one IntegrationRuntime (default { flightdetails = {} })."
  }
  validation {
    condition     = alltrue([for k, _ in var.runtimes : can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", k)) && length(k) <= 40])
    error_message = "runtimes keys must be lowercase DNS-1123 names of at most 40 characters."
  }
  validation {
    condition     = alltrue([for _, r in var.runtimes : r.git_commit == null || can(regex("^[0-9a-f]{12,40}$", r.git_commit))])
    error_message = "runtimes[*].git_commit must be a hex commit SHA (at least 12 characters)."
  }
  validation {
    condition     = alltrue([for _, r in var.runtimes : r.bar_builder == null || contains(["mqsicreatebar", "ibmint"], coalesce(r.bar_builder, "ibmint"))])
    error_message = "runtimes[*].bar_builder must be 'mqsicreatebar' or 'ibmint'."
  }
  validation {
    condition     = alltrue([for _, r in var.runtimes : r.replicas == null || coalesce(r.replicas, 1) >= 1])
    error_message = "runtimes[*].replicas must be at least 1."
  }
  validation {
    condition     = alltrue([for _, r in var.runtimes : r.e2e_span_processor == null || contains(["batch", "simple"], coalesce(r.e2e_span_processor, "batch"))])
    error_message = "runtimes[*].e2e_span_processor must be batch or simple."
  }
}

variable "ace_version" {
  description = "ACE version for the IntegrationRuntime (e.g. 13.0.9.0-r1). The installed operator must support it."
  type        = string
  nullable    = false
  default     = "13.0.9.0-r1"
}

variable "license_accept" {
  description = "Set to true to accept the IBM App Connect license terms."
  type        = bool
  nullable    = false
  default     = true

  validation {
    condition     = var.license_accept
    error_message = "You must accept the license (license_accept = true)."
  }
}

variable "license" {
  description = "App Connect license ID. Use L-RJGW-BUAA2R for ACE 13.0.8.0-r1 to 13.0.9.0-r1, and L-FKNW-4ZEBCP for 13.0.9.1-r1."
  type        = string
  nullable    = false
  default     = "L-RJGW-BUAA2R"
}

variable "license_use" {
  description = "App Connect license use. CloudPakForIntegration* values need CP4I Platform UI integration; AppConnectEnterprise* values run standalone."
  type        = string
  nullable    = false
  default     = "AppConnectEnterpriseNonProduction"

  validation {
    condition = contains([
      "CloudPakForIntegrationProduction",
      "CloudPakForIntegrationNonProduction",
      "CloudPakForIntegrationNonProductionFREE",
      "AppConnectEnterpriseProduction",
      "AppConnectEnterpriseNonProduction",
      "AppConnectEnterpriseNonProductionFREE",
    ], var.license_use)
    error_message = "license_use must be a valid App Connect value, e.g. AppConnectEnterpriseNonProduction."
  }
}

variable "replicas" {
  description = "Number of IntegrationRuntime replicas."
  type        = number
  nullable    = false
  default     = 1

  validation {
    condition     = var.replicas >= 1
    error_message = "replicas must be at least 1."
  }
}

variable "cpu_request" {
  description = "CPU request for the runtime container."
  type        = string
  nullable    = false
  default     = "300m"
}

variable "cpu_limit" {
  description = "CPU limit for the runtime container."
  type        = string
  nullable    = false
  default     = "1"
}

variable "memory_request" {
  description = "Memory request for the runtime container."
  type        = string
  nullable    = false
  default     = "512Mi"
}

variable "memory_limit" {
  description = "Memory limit for the runtime container."
  type        = string
  nullable    = false
  default     = "1Gi"
}

variable "runtime_wait_retries" {
  description = "Number of 20-second retries to wait for the IntegrationRuntime to become Ready."
  type        = number
  nullable    = false
  default     = 45
}

##############################################################################
# End-to-end monitoring (OpenTelemetry tracing)
#
# When enabled, the runtime sends OpenTelemetry traces to an end-to-end
# monitoring (Monitoring CR) collector, as in the IBM docs "Configuring App
# Connect runtime tracing for end-to-end monitoring". At apply time this module
# reads the trace-client token (Secret e2em in var.namespace, created by
# ../e2e-monitoring trace_clients) and builds an ACE vault holding it with the
# local ibmint. It then creates four Configurations (vaultarchive,
# vaultarchivekey, generic with the CA, serverconf) and adds them to the runtime.
# The token never goes into Terraform state or plan output.
##############################################################################

variable "enable_e2e_monitoring" {
  description = "Send OpenTelemetry traces from the IntegrationRuntime to end-to-end monitoring. Needs the e2em token Secret in namespace (../e2e-monitoring trace_clients) and ibmint in ace_install_dir."
  type        = bool
  nullable    = false
  default     = false
}

variable "e2e_monitoring_namespace" {
  description = "Namespace of the end-to-end monitoring Monitoring CR (by default the Platform UI namespace)."
  type        = string
  nullable    = false
  default     = "integration"
}

variable "e2e_monitoring_instance" {
  description = "Name of the Monitoring CR. Its status gives the internal gRPC collector endpoint."
  type        = string
  nullable    = false
  default     = "e2e-monitoring"
}

variable "e2e_otel_endpoint" {
  description = "OTLP gRPC endpoint for ACE exporterOtlpGrpcEndpoint. Null means read the internal grpcs endpoint from the Monitoring status, e.g. https://e2e-monitoring-e2em-collector.integration.svc:11801."
  type        = string
  default     = null
}

variable "e2e_token_secret" {
  description = "service-account-token Secret in namespace that holds the trace-client token (../e2e-monitoring names it e2em)."
  type        = string
  nullable    = false
  default     = "e2em"
}

variable "e2e_ca_configmap" {
  description = "ConfigMap in namespace with the collector CA under key service-ca.crt. The default, openshift-service-ca.crt, exists in every OpenShift namespace and signs the collector's service certificate."
  type        = string
  nullable    = false
  default     = "openshift-service-ca.crt"
}

variable "e2e_span_processor" {
  description = "ACE OpenTelemetry span processor: batch or simple."
  type        = string
  nullable    = false
  default     = "batch"

  validation {
    condition     = contains(["batch", "simple"], var.e2e_span_processor)
    error_message = "e2e_span_processor must be 'batch' or 'simple'."
  }
}

##############################################################################
# Root module ordering
##############################################################################

variable "wait_for" {
  description = "Used by the root module (../main.tf) to install this module after others: any value; every resource waits for it. Leave null when applying this folder on its own."
  type        = any
  default     = null
}
