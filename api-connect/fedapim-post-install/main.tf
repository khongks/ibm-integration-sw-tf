##############################################################################
# api-connect/fedapim-post-install: connect Federated API Management to API Connect
#
# Sets the Cloud Manager "API control plane" settings (cloud settings
# api_cp_setting). Default (authentication_type = "mTLS"): API Connect
# management talks to the FederatedAPIManagementCluster in this namespace:
#   authenticationType  mTLS
#   endpoint            FAM adminEndpoint, TLS client profile
#                       control-plane-api-admin-client-default
#                       (cert CN=federatedapimanagement-admin-client, the subject
#                       the FAM admin endpoint accepts: spec.adminClientSubjectDN)
#   ui_endpoint         FAM uiEndpoint
#   heartbeat_interval / metrics_sync_interval
#
# authentication_type = "apikey": the IBM SaaS API Control Plane instead
# (endpoint, instance_id, api_key; client profile tls-client-profile-default).
#
# Apply after management and fedapim are Running. Runs the fedapim step of
# ../modules/post-install/configure-apic.sh (same login and helpers as
# ../post-install). Idempotent; destroy leaves the settings in place.
##############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
}

module "fedapim_post_install" {
  source = "../modules/post-install"

  kubeconfig_path   = var.kubeconfig_path
  namespace         = var.namespace
  steps             = ["fedapim"]
  admin_password    = var.admin_password
  admin_user        = var.admin_user
  admin_realm       = var.admin_realm
  availability_zone = var.availability_zone
  insecure          = var.insecure
  rerun             = var.rerun

  fedapim = {
    authentication_type   = var.authentication_type
    endpoint              = var.endpoint
    ui_endpoint           = var.ui_endpoint
    instance_id           = var.instance_id
    api_key               = var.api_key
    tls_client_profile    = var.tls_client_profile
    enabled               = var.enabled
    heartbeat_interval    = var.heartbeat_interval
    metrics_sync_interval = var.metrics_sync_interval
    runtime_name          = var.runtime_name
  }
}
