##############################################################################
# IBM Integration Software 16.2.1: one apply, installed in dependency order
#
#   1  cert-manager              install_cert_manager           (default true)
#   2  foundational services     install_foundational_services  (default false)
#   3  Platform UI               install_platform_ui            (default true)
#   4  Automation assets         install_asset_repository       (default false)
#   5  MQ                        install_mq                     (default true)
#   6  ACE Dashboard             install_ace_dashboard          (default true)
#   7  ACE Designer              install_ace_designer           (default true)
#   8  ACE IntegrationRuntime    install_ace_runtime            (default false)
#   9  End-to-end monitoring     install_e2e_monitoring         (default true)
#  10  API Connect               install_api_connect            (default false)
#  11  Event Endpoint Management install_event_endpoint_mgmt    (default false)
#  12  DataPower Gateway         install_datapower              (default false)
#
# Each module waits for the modules it needs (see wait_for in modules.tf);
# modules that don't depend on each other install in parallel:
#
#   cert-manager --+--> Platform UI --+--> Automation assets
#                  |                  +--> ACE Dashboard --> ACE Designer --> ACE runtime --+
#                  +--> MQ -----------------------------------------------------------------+--> e2e monitoring
#                  +--> foundational services --> API Connect
#                  +--> Platform UI --> Event Endpoint Management
#                  API Connect operators --> DataPower Gateway (reuses API Connect's
#                  DataPower operator when in its namespace)
#
#   (ACE waits for Platform UI so the CP4I Keycloak exists when Dashboard or
#   Designer use it; e2e monitoring waits for every module it traces.)
#
# The modules are the sibling folders (../<name>), linked into ./modules
# without their providers.tf. Every folder can still be applied on its own,
# but don't manage the same install from both places (see README.md).
##############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~> 1.14"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.20.0, < 4.0.0"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.0.0"
    }
  }
}

provider "kubernetes" {
  config_path = pathexpand(var.kubeconfig_path)
}

provider "kubectl" {
  config_path      = pathexpand(var.kubeconfig_path)
  load_config_file = true
}

provider "tls" {}

##############################################################################
# Platform mode (this root module)
#
# App Connect and MQ installed here are part of the integration platform: they
# use the Platform UI Keycloak and CloudPakForIntegration licensing. For
# standalone App Connect or MQ, apply their folders (../ace-dashboard, ../mq,
# ...) on their own instead.
#
# var.operator_scope:
#   cluster    operators in openshift-operators, watching all namespaces.
#              Platform UI in integration; App Connect and MQ in any namespace
#              (default ace and ibm-mq).
#   namespace  operators in the Platform UI namespace. The IBM Integration and
#              App Connect operators have no MultiNamespace install mode, so
#              App Connect and MQ must be in that namespace too.
#
# Platform UI owns its namespace, OperatorGroup and pull secret; modules in
# the same namespace reuse them. ACE Designer reuses the Dashboard's App
# Connect operator.
##############################################################################

locals {
  cluster_scoped     = var.operator_scope == "cluster"
  operator_namespace = local.cluster_scoped ? "openshift-operators" : null
  # Platform UI Keycloak and its initial admin credentials.
  keycloak_ns = local.cluster_scoped ? "ibm-common-services" : local.pui_ns

  pui_ns      = coalesce(try(var.platform_ui.namespace, null), "integration")
  ar_ns       = coalesce(try(var.asset_repository.namespace, null), local.pui_ns)
  e2em_ns     = coalesce(try(var.e2e_monitoring.namespace, null), local.pui_ns)
  mq_ns       = coalesce(try(var.mq.namespace, null), local.cluster_scoped ? "ibm-mq" : local.pui_ns)
  ace_ns      = coalesce(try(var.ace_dashboard.namespace, null), local.cluster_scoped ? "ace" : local.pui_ns)
  designer_ns = coalesce(try(var.ace_designer.namespace, null), local.ace_ns)
  eem_ns      = coalesce(try(var.event_endpoint_mgmt.namespace, null), local.cluster_scoped ? "eem" : local.pui_ns)

  ar_shares_pui   = var.install_platform_ui && local.ar_ns == local.pui_ns
  e2em_shares_pui = var.install_platform_ui && local.e2em_ns == local.pui_ns
  ace_shares_pui  = var.install_platform_ui && local.ace_ns == local.pui_ns
  mq_shares_pui   = var.install_platform_ui && local.mq_ns == local.pui_ns
  eem_shares_pui  = var.install_platform_ui && local.eem_ns == local.pui_ns

  # DataPower: with API Connect, its namespace by default, to reuse the
  # DataPower operator API Connect installs there (namespace-scoped). Elsewhere,
  # a new operator: namespace-scoped next to API Connect's (a cluster-scoped one
  # would clash with it in OLM), else per operator_scope.
  apic_ns               = coalesce(try(var.api_connect.namespace, null), "apic")
  dp_ns                 = coalesce(try(var.datapower.namespace, null), var.install_api_connect ? local.apic_ns : (local.cluster_scoped ? "datapower" : local.pui_ns))
  dp_shares_apic        = var.install_api_connect && local.dp_ns == local.apic_ns
  dp_shares_pui         = !local.dp_shares_apic && var.install_platform_ui && local.dp_ns == local.pui_ns
  dp_operator_namespace = try(var.datapower.operator_namespace, null) != null ? var.datapower.operator_namespace : (var.install_api_connect ? null : local.operator_namespace)
  # Designer reuses the Dashboard's operator: cluster-wide, or in its namespace.
  designer_shares_operator = var.install_ace_dashboard && (local.cluster_scoped || local.designer_ns == local.ace_ns)
  designer_shares_secret   = var.install_ace_dashboard && local.designer_ns == local.ace_ns

  # Platform mode: CloudPakForIntegration licensing and the Platform UI
  # Keycloak. The Keycloak CRD isn't there at plan time on a fresh cluster, so
  # the root sets these instead of relying on the modules' auto-detection.
  ace_license_use      = try(var.ace_dashboard.license_use, "CloudPakForIntegrationNonProduction")
  designer_license_use = try(var.ace_designer.license_use, "CloudPakForIntegrationNonProduction")
  ace_keycloak         = coalesce(try(var.ace_dashboard.enable_integration_keycloak, null), true)
  designer_keycloak    = coalesce(try(var.ace_designer.enable_integration_keycloak, null), true)
  mq_web_console_auth  = coalesce(try(var.mq.web_console_auth, null), "integration-keycloak")
  eem_auth_type        = try(var.event_endpoint_mgmt.auth_type, null) != null ? var.event_endpoint_mgmt.auth_type : (var.install_platform_ui ? "INTEGRATION_KEYCLOAK" : null)
  # API Connect: apiconnect-operator/cp4i (Platform UI + Keycloak) stays false.
  # Its webhook allows true only on a ManagementCluster created by the top-level
  # APIConnectCluster CR (this repo creates one CR per subsystem), and the
  # annotation can't change after creation. Override with api_connect.cp4i.
  apic_cp4i = try(var.api_connect.cp4i, false)
  # MQ under the IBM Integration Software 16.2.1 license L-VCNK-GTT2F3 (needed
  # for integration-keycloak), set in modules.tf; override with mq = { license = "..." }.

  # The modules check at plan time that cert-manager is running. When this
  # apply installs it, the ordering guarantees it instead.
  require_cert_manager = !var.install_cert_manager

  # IntegrationRuntime tracing to end-to-end monitoring (ace_runtime =
  # { enable_e2e_monitoring = true }, or per entry of ace_runtime.runtimes):
  # the namespace gets a trace client (the e2em token), and the runtimes are
  # installed after e2e monitoring.
  ace_rt_ns = coalesce(try(var.ace_runtime.namespace, null), local.ace_ns)
  # Any runtime with tracing: its entry's enable_e2e_monitoring, else the
  # module-level one (as resolved in ../ace-runtime).
  ace_runtimes = coalesce(try(var.ace_runtime.runtimes, null), { flightdetails = {} })
  ace_runtime_e2e = var.install_ace_runtime && anytrue([
    for name in keys(local.ace_runtimes) : coalesce(
      try(local.ace_runtimes[name].enable_e2e_monitoring, null),
      try(var.ace_runtime.enable_e2e_monitoring, null),
      false,
    )
  ])

  # Queue managers tracing to end-to-end monitoring: e2e_monitoring on the
  # entry, else the flavor's flavor.json setting (or its base flavor's), as
  # resolved in ../mq. Their namespace gets a trace client (Secret e2em,
  # ConfigMap e2em-ca) and they are created after e2e monitoring.
  mq_qms = coalesce(try(var.mq.queue_managers, null), {})
  mq_qm_flavors = {
    for name in(length(local.mq_qms) > 0 ? keys(local.mq_qms) : ["qm"]) : name => {
      own = coalesce(try(local.mq_qms[name].flavor, null), try(var.mq.flavor, null), "default")
      e2e = try(local.mq_qms[name].e2e_monitoring, null)
    }
  }
  mq_flavor_dir = {
    for name, f in local.mq_qm_flavors : name => strcontains(f.own, "/") ? f.own : "${path.module}/mq/flavors/${f.own}"
  }
  # The flavor's settings.e2e_monitoring, else its base flavor's (null = unset).
  mq_flavor_e2e = {
    for name, d in local.mq_flavor_dir : name => try(coalesce(
      try(tobool(jsondecode(file("${d}/flavor.json")).settings.e2e_monitoring), null),
      try(tobool(jsondecode(file("${path.module}/mq/flavors/${jsondecode(file("${d}/flavor.json")).base}/flavor.json")).settings.e2e_monitoring), null),
    ), false)
  }
  mq_e2e = var.install_mq && anytrue([
    for name, f in local.mq_qm_flavors : f.e2e != null ? f.e2e : local.mq_flavor_e2e[name]
  ])

  # End-to-end monitoring: trace the MQ and ACE namespaces installed here,
  # plus any trace_clients given in var.e2e_monitoring.
  trace_clients = merge(
    local.ace_runtime_e2e ? { (local.ace_rt_ns) = { create_ca_configmap = false } } : {},
    (var.trace_installed_namespaces || local.mq_e2e) && var.install_mq ? { (local.mq_ns) = {} } : {},
    var.trace_installed_namespaces && var.install_ace_dashboard ? { (local.ace_ns) = {} } : {},
    try(var.e2e_monitoring.trace_clients, {}),
  )
}

# Cluster scope: the Platform UI operator installs the Keycloak operator in
# ibm-common-services by default, and that namespace must exist first.
resource "kubernetes_namespace_v1" "ibm_common_services" {
  count = local.cluster_scoped && var.install_platform_ui ? 1 : 0

  metadata {
    name   = "ibm-common-services"
    labels = { "ibm-integration-tf/owner" = "root" }
  }

  lifecycle {
    ignore_changes = [metadata[0].annotations, metadata[0].labels]
  }
}

##############################################################################
# MQ inputs: admin password (generated unless given) and the apps domain
##############################################################################

resource "random_password" "mq_admin" {
  count   = var.install_mq && var.mq_admin_password == null ? 1 : 0
  length  = 20
  special = false
}

locals {
  mq_admin_password = coalesce(var.mq_admin_password, try(random_password.mq_admin[0].result, null), "unused")
}

data "kubernetes_resource" "ingress_config" {
  count       = var.install_mq && try(var.mq.cluster_ingress_domain, null) == null ? 1 : 0
  api_version = "config.openshift.io/v1"
  kind        = "Ingress"

  metadata {
    name = "cluster"
  }
}

locals {
  mq_ingress_domain = coalesce(
    try(var.mq.cluster_ingress_domain, null),
    try(data.kubernetes_resource.ingress_config[0].object.spec.domain, null),
    "unused"
  )
}

##############################################################################
# Checks
##############################################################################

# The operator scope this install was created with. ignore_changes keeps the first
# value, so the check below can compare it with var.operator_scope.
resource "terraform_data" "operator_scope" {
  input = var.operator_scope

  lifecycle {
    ignore_changes = [input]
  }
}

resource "terraform_data" "checks" {
  input = "16.2.1"

  lifecycle {
    precondition {
      condition     = terraform_data.operator_scope.output == var.operator_scope
      error_message = "This install was created with operator_scope = \"${terraform_data.operator_scope.output}\". Switching to \"${var.operator_scope}\" moves the operators between namespaces and would remove running ones, so it isn't done in place: run tofu destroy, then apply with the new scope."
    }
    precondition {
      condition = alltrue([
        for m, keys_ in local.module_settings_keys :
        length(setsubtract(keys(try(local.settings[m], {})), keys_)) == 0
      ])
      error_message = join("\n", concat(["Unknown keys in module settings (typo?):"], [
        for m, keys_ in local.module_settings_keys :
        "  ${m}: ${join(", ", setsubtract(keys(try(local.settings[m], {})), keys_))}"
        if length(setsubtract(keys(try(local.settings[m], {})), keys_)) > 0
      ]))
    }
    precondition {
      condition = length(trimspace(var.entitlement_key)) > 0 || !anytrue([
        var.install_platform_ui, var.install_mq, var.install_ace_dashboard,
        var.install_ace_designer, var.install_e2e_monitoring, var.install_asset_repository, var.install_api_connect,
        var.install_event_endpoint_mgmt, var.install_datapower,
      ])
      error_message = "entitlement_key is empty. The IBM images come from cp.icr.io: export TF_VAR_entitlement_key=<key>"
    }
    precondition {
      condition = !(!local.cluster_scoped && (
        (var.install_ace_dashboard && local.ace_ns != local.pui_ns) ||
        (var.install_ace_designer && local.designer_ns != local.pui_ns) ||
        (var.install_ace_runtime && coalesce(try(var.ace_runtime.namespace, null), local.ace_ns) != local.pui_ns) ||
        (var.install_mq && local.mq_ns != local.pui_ns) ||
        (var.install_event_endpoint_mgmt && local.eem_auth_type == "INTEGRATION_KEYCLOAK" && local.eem_ns != local.pui_ns)
      ))
      error_message = "operator_scope = \"namespace\": the IBM Integration and App Connect operators run in the Platform UI namespace (${local.pui_ns}) and watch only that namespace, so App Connect, MQ and Event Endpoint Management (with the Platform UI Keycloak) must be installed there too. Remove the namespace overrides, or use operator_scope = \"cluster\" to put them in their own namespaces. For standalone App Connect or MQ, apply their folders on their own."
    }
    precondition {
      condition     = var.install_platform_ui || !anytrue([var.install_mq, var.install_ace_dashboard, var.install_ace_designer, var.install_ace_runtime])
      error_message = "This root module installs App Connect and MQ in platform mode (Platform UI Keycloak), so it needs install_platform_ui = true. For standalone App Connect or MQ, apply ../ace-dashboard, ../ace-designer, ../ace-runtime or ../mq on their own."
    }
    precondition {
      condition     = !var.install_ace_designer || var.install_ace_dashboard || try(var.ace_designer.operator_install, "auto") != "never"
      error_message = "ace_designer.operator_install = \"never\" needs an App Connect operator: enable install_ace_dashboard or use \"auto\"."
    }
  }
}

locals {
  settings = {
    cert_manager          = var.cert_manager
    foundational_services = var.foundational_services
    platform_ui           = var.platform_ui
    asset_repository      = var.asset_repository
    mq                    = var.mq
    ace_dashboard         = var.ace_dashboard
    ace_designer          = var.ace_designer
    ace_runtime           = var.ace_runtime
    e2e_monitoring        = var.e2e_monitoring
    api_connect           = var.api_connect
    event_endpoint_mgmt   = var.event_endpoint_mgmt
    datapower             = var.datapower
  }
}
