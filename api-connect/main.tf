##############################################################################
# api-connect: all API Connect 12.1.1.4 subsystems in one apply
#
#   operators     ./modules/operators, once for the whole namespace
#   management    install_management   (default true)
#   apigateway    install_apigateway   (default true)
#   analytics     install_analytics    (default true)
#   devportal     install_devportal    (default true)   waits for analytics
#   fedapim       install_fedapim      (default true)   waits for analytics
#   nanogateway   install_nanogateway  (default false)  needs the release files
#   post_install  install_post_install (default false)  Cloud Manager mail + topology
#   fedapim_post_install                                  API control plane (FAM) settings,
#                 install_fedapim_post_install (default false), after post_install
#
# Calls the ./modules/<component> modules directly. Don't also apply the
# per-component folders against the same namespace: use one or the other.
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
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

locals {
  enabled = {
    management  = var.install_management
    apigateway  = var.install_apigateway
    analytics   = var.install_analytics
    devportal   = var.install_devportal
    fedapim     = var.install_fedapim
    nanogateway = var.install_nanogateway
  }
  any_enabled     = anytrue(values(local.enabled))
  operators_ready = try(module.operators[0].ready, null)
}

##############################################################################
# Operators, namespace and pull secret: installed once for every subsystem.
# Each operator is still skipped if it already runs on the cluster.
##############################################################################

module "operators" {
  count  = local.any_enabled ? 1 : 0
  source = "./modules/operators"

  kubeconfig_path  = var.kubeconfig_path
  namespace        = var.namespace
  owner            = "apic"
  entitlement_key  = var.entitlement_key
  create_namespace = var.create_namespace
  # The DataPower operator is needed by apigateway; operators.install_datapower overrides.
  settings = merge({ install_datapower = var.install_apigateway }, var.operators)
  wait_for = var.wait_for
}

##############################################################################
# Subsystems
##############################################################################

module "management" {
  count  = var.install_management ? 1 : 0
  source = "./modules/management"

  kubeconfig_path   = var.kubeconfig_path
  entitlement_key   = var.entitlement_key
  namespace         = var.namespace
  create_namespace  = var.create_namespace
  operators         = {}
  operators_enabled = false
  upstream          = local.operators_ready

  apic_version   = try(var.management.apic_version, var.apic_version)
  license_accept = try(var.management.license_accept, var.license_accept)
  license        = try(var.management.license, var.license)
  license_use    = try(var.management.license_use, var.license_use)
  license_metric = try(var.management.license_metric, var.license_metric)
  cp4i           = try(var.management.cp4i, var.cp4i)

  # per-component settings from var.management; null/absent = the module default
  instance_name  = try(var.management.instance_name, null)
  profile        = try(var.management.profile, null)
  spec_overrides = try(var.management.spec_overrides, null)
  wait_retries   = try(var.management.wait_retries, null)
  storage_class  = try(var.management.storage_class, null)
}

module "apigateway" {
  count  = var.install_apigateway ? 1 : 0
  source = "./modules/apigateway"

  kubeconfig_path   = var.kubeconfig_path
  entitlement_key   = var.entitlement_key
  namespace         = var.namespace
  create_namespace  = var.create_namespace
  operators         = {}
  operators_enabled = false
  upstream          = local.operators_ready

  apic_version   = try(var.apigateway.apic_version, var.apic_version)
  license_accept = try(var.apigateway.license_accept, var.license_accept)
  license        = try(var.apigateway.license, var.license)
  license_use    = try(var.apigateway.license_use, var.license_use)
  license_metric = try(var.apigateway.license_metric, var.license_metric)
  cp4i           = try(var.apigateway.cp4i, var.cp4i)

  # per-component settings from var.apigateway; null/absent = the module default
  instance_name                 = try(var.apigateway.instance_name, null)
  profile                       = try(var.apigateway.profile, null)
  spec_overrides                = try(var.apigateway.spec_overrides, null)
  wait_retries                  = try(var.apigateway.wait_retries, null)
  admin_password                = try(var.apigateway.admin_password, null)
  token_management_enabled      = try(var.apigateway.token_management_enabled, null)
  storage_class                 = try(var.apigateway.storage_class, null)
  token_management_storage_size = try(var.apigateway.token_management_storage_size, null)
}

module "analytics" {
  count  = var.install_analytics ? 1 : 0
  source = "./modules/analytics"

  kubeconfig_path   = var.kubeconfig_path
  entitlement_key   = var.entitlement_key
  namespace         = var.namespace
  create_namespace  = var.create_namespace
  operators         = {}
  operators_enabled = false
  upstream          = local.operators_ready

  apic_version   = try(var.analytics.apic_version, var.apic_version)
  license_accept = try(var.analytics.license_accept, var.license_accept)
  license        = try(var.analytics.license, var.license)
  license_use    = try(var.analytics.license_use, var.license_use)
  license_metric = try(var.analytics.license_metric, var.license_metric)
  cp4i           = try(var.analytics.cp4i, var.cp4i)

  # per-component settings from var.analytics; null/absent = the module default
  instance_name                 = try(var.analytics.instance_name, null)
  profile                       = try(var.analytics.profile, null)
  spec_overrides                = try(var.analytics.spec_overrides, null)
  wait_retries                  = try(var.analytics.wait_retries, null)
  analytics_mode                = try(var.analytics.analytics_mode, null)
  devportal_mode                = try(var.analytics.devportal_mode, null)
  federated_api_management_mode = try(var.analytics.federated_api_management_mode, null)
  storage_class                 = try(var.analytics.storage_class, null)
  storage_size                  = try(var.analytics.storage_size, null)
}

module "devportal" {
  count  = var.install_devportal ? 1 : 0
  source = "./modules/devportal"

  kubeconfig_path   = var.kubeconfig_path
  entitlement_key   = var.entitlement_key
  namespace         = var.namespace
  create_namespace  = var.create_namespace
  operators         = {}
  operators_enabled = false
  upstream          = [local.operators_ready, try(module.analytics[0].endpoints, null)]
  # analytics created in this same apply: wait for it instead of checking at plan time
  check_analytics = !var.install_analytics

  apic_version   = try(var.devportal.apic_version, var.apic_version)
  license_accept = try(var.devportal.license_accept, var.license_accept)
  license        = try(var.devportal.license, var.license)
  license_use    = try(var.devportal.license_use, var.license_use)
  license_metric = try(var.devportal.license_metric, var.license_metric)
  cp4i           = try(var.devportal.cp4i, var.cp4i)

  # per-component settings from var.devportal; null/absent = the module default
  instance_name       = try(var.devportal.instance_name, null)
  profile             = try(var.devportal.profile, null)
  spec_overrides      = try(var.devportal.spec_overrides, null)
  wait_retries        = try(var.devportal.wait_retries, null)
  admin_password      = try(var.devportal.admin_password, null)
  is_standalone       = try(var.devportal.is_standalone, null)
  analytics_name      = try(var.devportal.analytics_name, null)
  analytics_namespace = try(var.devportal.analytics_namespace, null)
}

module "fedapim" {
  count  = var.install_fedapim ? 1 : 0
  source = "./modules/fedapim"

  kubeconfig_path   = var.kubeconfig_path
  entitlement_key   = var.entitlement_key
  namespace         = var.namespace
  create_namespace  = var.create_namespace
  operators         = {}
  operators_enabled = false
  upstream          = [local.operators_ready, try(module.analytics[0].endpoints, null)]
  # analytics created in this same apply: wait for it instead of checking at plan time
  check_analytics = !var.install_analytics

  apic_version   = try(var.fedapim.apic_version, var.apic_version)
  license_accept = try(var.fedapim.license_accept, var.license_accept)
  license        = try(var.fedapim.license, var.license)
  license_use    = try(var.fedapim.license_use, var.license_use)
  license_metric = try(var.fedapim.license_metric, var.license_metric)
  cp4i           = try(var.fedapim.cp4i, var.cp4i)

  # per-component settings from var.fedapim; null/absent = the module default
  instance_name       = try(var.fedapim.instance_name, null)
  profile             = try(var.fedapim.profile, null)
  spec_overrides      = try(var.fedapim.spec_overrides, null)
  wait_retries        = try(var.fedapim.wait_retries, null)
  analytics_name      = try(var.fedapim.analytics_name, null)
  analytics_namespace = try(var.fedapim.analytics_namespace, null)
}

module "nanogateway" {
  count  = var.install_nanogateway ? 1 : 0
  source = "./modules/nanogateway"

  kubeconfig_path   = var.kubeconfig_path
  entitlement_key   = var.entitlement_key
  namespace         = var.namespace
  create_namespace  = var.create_namespace
  operators         = {}
  operators_enabled = false
  upstream          = local.operators_ready

  apic_version   = try(var.nanogateway.apic_version, var.apic_version)
  license_accept = try(var.nanogateway.license_accept, var.license_accept)
  license        = try(var.nanogateway.license, var.license)
  license_use    = try(var.nanogateway.license_use, var.license_use)
  license_metric = try(var.nanogateway.license_metric, var.license_metric)
  cp4i           = try(var.nanogateway.cp4i, var.cp4i)

  # per-component settings from var.nanogateway; null/absent = the module default
  instance_name           = try(var.nanogateway.instance_name, null)
  profile                 = try(var.nanogateway.profile, null)
  spec_overrides          = try(var.nanogateway.spec_overrides, null)
  wait_retries            = try(var.nanogateway.wait_retries, null)
  image_registry          = try(var.nanogateway.image_registry, null)
  gateway_domain          = try(var.nanogateway.gateway_domain, null)
  enable_wildcard_routes  = try(var.nanogateway.enable_wildcard_routes, null)
  release_files_dir       = try(var.nanogateway.release_files_dir, null)
  nano_image_registry     = try(var.nanogateway.nano_image_registry, null)
  nano_operator_install   = try(var.nanogateway.nano_operator_install, null)
  nano_operator_namespace = try(var.nanogateway.nano_operator_namespace, null)
  redis_hosts             = try(var.nanogateway.redis_hosts, null)
  redis_port              = try(var.nanogateway.redis_port, null)
  redis_credential_secret = try(var.nanogateway.redis_credential_secret, null)
  redis_tls_secret        = try(var.nanogateway.redis_tls_secret, null)
  valkey_operator_install = try(var.nanogateway.valkey_operator_install, null)
  valkey_storage_size     = try(var.nanogateway.valkey_storage_size, null)
  storage_class           = try(var.nanogateway.storage_class, null)
}

##############################################################################
# Post-install: mail server and topology in Cloud Manager (after every subsystem)
##############################################################################

module "post_install" {
  count  = var.install_post_install ? 1 : 0
  source = "./modules/post-install"

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  upstream = [
    module.management[*], module.apigateway[*], module.analytics[*],
    module.devportal[*], module.fedapim[*], module.nanogateway[*],
  ]

  # settings from var.post_install; null/absent = the module default
  steps                  = try(var.post_install.steps, null)
  admin_password         = try(var.post_install.admin_password, null)
  admin_user             = try(var.post_install.admin_user, null)
  admin_realm            = try(var.post_install.admin_realm, null)
  availability_zone      = try(var.post_install.availability_zone, null)
  insecure               = try(var.post_install.insecure, null)
  smtp                   = try(var.post_install.smtp, null)
  service_names          = try(var.post_install.service_names, null)
  nano_api_endpoint_base = try(var.post_install.nano_api_endpoint_base, null)
  link_analytics         = try(var.post_install.link_analytics, null)
  fedapim                = try(var.post_install.fedapim, null)
  rerun                  = try(var.post_install.rerun, null)
}

# Federated API Management: Cloud Manager API control plane settings. Runs after
# every subsystem is Running and after post_install (when enabled).
locals {
  # Unwrapped so the script log isn't suppressed; api_key is sensitive again in the module.
  fpi = nonsensitive(var.fedapim_post_install)
}

module "fedapim_post_install" {
  count  = var.install_fedapim_post_install ? 1 : 0
  source = "./modules/post-install"

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  steps           = ["fedapim"]
  upstream = [
    module.management[*], module.apigateway[*], module.analytics[*],
    module.devportal[*], module.fedapim[*], module.nanogateway[*],
    module.post_install[*].done,
  ]

  # login: fedapim_post_install.<key>, else post_install.<key>, else the module default
  admin_password    = try(local.fpi.admin_password, var.post_install.admin_password, null)
  admin_user        = try(local.fpi.admin_user, var.post_install.admin_user, null)
  admin_realm       = try(local.fpi.admin_realm, var.post_install.admin_realm, null)
  availability_zone = try(local.fpi.availability_zone, var.post_install.availability_zone, null)
  insecure          = try(local.fpi.insecure, var.post_install.insecure, null)
  rerun             = try(local.fpi.rerun, null)

  fedapim = {
    authentication_type   = try(local.fpi.authentication_type, null)
    endpoint              = try(local.fpi.endpoint, null)
    ui_endpoint           = try(local.fpi.ui_endpoint, null)
    instance_id           = try(local.fpi.instance_id, null)
    api_key               = try(local.fpi.api_key, null)
    tls_client_profile    = try(local.fpi.tls_client_profile, null)
    enabled               = try(local.fpi.enabled, null)
    heartbeat_interval    = try(local.fpi.heartbeat_interval, null)
    metrics_sync_interval = try(local.fpi.metrics_sync_interval, null)
    runtime_name          = try(local.fpi.runtime_name, null)
  }
}
