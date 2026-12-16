##############################################################################
# modules/post-install: configure API Connect in Cloud Manager
#
#   mail         SMTP mail server + notification sender
#   analytics    register the analytics service
#   gateway      register the DataPower API Gateway, link analytics
#   portal       register the Developer Portal
#   nanogateway  register the DataPower Nano Gateway, link analytics
#   eventgateway Event Endpoint Management as an Event Gateway Service; not in the default steps
#   fedapim      Federated API Management (API control plane: mTLS to FAM in this
#                namespace, or apikey to the IBM SaaS control plane); not in the default steps
#
# Runs ./configure-apic.sh (platform REST API, curl + jq) at apply time. The
# script is idempotent; it runs again when it, or the settings, change, or when
# var.rerun changes. Destroy leaves the configuration in place.
# Needs on the machine running tofu: bash, kubectl, curl, jq, openssl.
##############################################################################

terraform {
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
}

locals {
  script = "${path.module}/configure-apic.sh"
  # var.fedapim is sensitive only for api_key, which goes to the provisioner
  # environment (not stored) and the secrets hash; the rest is plain settings.
  fam = nonsensitive(var.fedapim)

  # Non-secret settings, passed as environment variables.
  env = {
    KUBECONFIG                = pathexpand(var.kubeconfig_path)
    APIC_NAMESPACE            = var.namespace
    APIC_ADMIN_USER           = var.admin_user
    APIC_ADMIN_REALM          = var.admin_realm
    APIC_AVAILABILITY_ZONE    = var.availability_zone
    APIC_INSECURE             = tostring(var.insecure)
    ANALYTICS_SERVICE_NAME    = var.service_names.analytics
    GATEWAY_SERVICE_NAME      = var.service_names.gateway
    PORTAL_SERVICE_NAME       = var.service_names.portal
    NANO_SERVICE_NAME         = var.service_names.nanogateway
    NANO_API_ENDPOINT_BASE    = var.nano_api_endpoint_base == null ? "" : var.nano_api_endpoint_base
    LINK_ANALYTICS            = tostring(var.link_analytics)
    FAM_AUTH_TYPE             = local.fam.authentication_type
    FAM_ENDPOINT              = local.fam.endpoint == null ? "" : local.fam.endpoint
    FAM_UI_ENDPOINT           = local.fam.ui_endpoint == null ? "" : local.fam.ui_endpoint
    FAM_INSTANCE_ID           = local.fam.instance_id == null ? "" : local.fam.instance_id
    FAM_TLS_CLIENT_PROFILE    = local.fam.tls_client_profile == null ? "" : local.fam.tls_client_profile
    FAM_ENABLED               = tostring(local.fam.enabled)
    FAM_HEARTBEAT_INTERVAL    = tostring(local.fam.heartbeat_interval)
    FAM_METRICS_SYNC_INTERVAL = tostring(local.fam.metrics_sync_interval)
    FAM_RUNTIME_NAME          = local.fam.runtime_name == null ? "" : local.fam.runtime_name
    EEM_NAMESPACE             = var.eventgateway.namespace
    EEM_INSTANCE              = var.eventgateway.instance_name == null ? "" : var.eventgateway.instance_name
    EEM_GATEWAY               = var.eventgateway.gateway_name == null ? "" : var.eventgateway.gateway_name
    EEM_SERVICE_NAME          = var.eventgateway.service_name
    EEM_MTLS                  = tostring(var.eventgateway.mtls)
    EEM_CLIENT_SUBJECT_DN     = var.eventgateway.client_subject_dn == null ? "" : var.eventgateway.client_subject_dn
    EEM_APIC_CA_SECRET        = var.eventgateway.apic_ca_secret == null ? "" : var.eventgateway.apic_ca_secret
    EEM_JWKS_URL              = var.eventgateway.jwks_url == null ? "" : var.eventgateway.jwks_url
    EEM_WAIT_RETRIES          = tostring(var.eventgateway.wait_retries)
    SMTP_NAME                 = nonsensitive(var.smtp.name)
    SMTP_HOST                 = nonsensitive(var.smtp.host)
    SMTP_PORT                 = nonsensitive(tostring(var.smtp.port))
    SMTP_USER                 = nonsensitive(var.smtp.username)
    SMTP_TLS_CLIENT_PROFILE   = nonsensitive(var.smtp.tls_client_profile)
    SMTP_SENDER_NAME          = nonsensitive(var.smtp.sender_name)
    SMTP_SENDER_EMAIL         = nonsensitive(var.smtp.sender_email)
  }
}

# Ordering hook (see var.upstream).
resource "terraform_data" "upstream" {
  input = var.upstream
}

resource "null_resource" "configure" {
  depends_on = [terraform_data.upstream]

  triggers = {
    script   = filesha256(local.script)
    steps    = join(" ", var.steps)
    settings = sha256(jsonencode(local.env))
    # hashes only: a changed password re-runs the script without storing it
    secrets = nonsensitive(sha256(jsonencode([var.admin_password, var.smtp.password, local.fam.api_key])))
    rerun   = var.rerun
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    # nonsensitive: a sensitive value here would suppress the script's whole log.
    # Provisioner environments are neither shown in the plan nor stored in state,
    # and the script never prints them.
    environment = merge(local.env, {
      APIC_ADMIN_PASSWORD = nonsensitive(var.admin_password == null ? "" : var.admin_password)
      SMTP_PASSWORD       = nonsensitive(var.smtp.password)
      FAM_API_KEY         = local.fam.api_key == null ? "" : local.fam.api_key
    })
    command = "bash '${local.script}' ${join(" ", var.steps)}"
  }
}
