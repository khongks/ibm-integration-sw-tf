##############################################################################
# api-connect/post-install: configure API Connect in Cloud Manager
#
#   mail         SMTP mail server + notification sender
#   analytics    register the analytics service
#   gateway      register the DataPower API Gateway, link analytics
#   portal       register the Developer Portal
#   nanogateway  register the DataPower Nano Gateway, link analytics
#
# Apply after the subsystems are Running. Subsystems that aren't installed are
# skipped. Standalone root module around ../modules/post-install; the
# api-connect root module (../main.tf) calls it with install_post_install = true.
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

module "post_install" {
  source = "../modules/post-install"

  kubeconfig_path        = var.kubeconfig_path
  namespace              = var.namespace
  steps                  = var.steps
  admin_password         = var.admin_password
  admin_user             = var.admin_user
  admin_realm            = var.admin_realm
  availability_zone      = var.availability_zone
  insecure               = var.insecure
  smtp                   = var.smtp
  service_names          = var.service_names
  nano_api_endpoint_base = var.nano_api_endpoint_base
  link_analytics         = var.link_analytics
  fedapim                = var.fedapim
  eventgateway           = var.eventgateway
  rerun                  = var.rerun
}
