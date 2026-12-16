output "installed" {
  description = "Which modules this configuration manages."
  value = {
    cert_manager          = var.install_cert_manager
    foundational_services = var.install_foundational_services
    platform_ui           = var.install_platform_ui
    asset_repository      = var.install_asset_repository
    mq                    = var.install_mq
    ace_dashboard         = var.install_ace_dashboard
    ace_designer          = var.install_ace_designer
    ace_runtime           = var.install_ace_runtime
    e2e_monitoring        = var.install_e2e_monitoring
    api_connect           = var.install_api_connect
    event_endpoint_mgmt   = var.install_event_endpoint_mgmt
    datapower             = var.install_datapower
  }
}

output "namespaces" {
  description = "Namespace of each installed capability."
  value = merge(
    var.install_cert_manager ? { cert_manager = module.cert_manager[0].cert_manager_namespace } : {},
    var.install_foundational_services ? { foundational_services = module.foundational_services[0].namespace } : {},
    var.install_platform_ui ? { platform_ui = local.pui_ns } : {},
    var.install_asset_repository ? { asset_repository = local.ar_ns } : {},
    var.install_mq ? { mq = local.mq_ns } : {},
    var.install_ace_dashboard ? { ace_dashboard = local.ace_ns } : {},
    var.install_ace_designer ? { ace_designer = local.designer_ns } : {},
    var.install_e2e_monitoring ? { e2e_monitoring = local.e2em_ns } : {},
    var.install_api_connect ? { api_connect = module.api_connect[0].namespace } : {},
    var.install_event_endpoint_mgmt ? { event_endpoint_mgmt = local.eem_ns } : {},
    var.install_datapower ? { datapower = local.dp_ns } : {},
  )
}

output "urls" {
  description = "UI and API URLs of the installed capabilities."
  value = {
    platform_ui       = try(module.platform_ui[0].platform_ui_url, null)
    asset_repository  = try(module.asset_repository[0].ui_url, null)
    ace_dashboard     = try(module.ace_dashboard[0].dashboard_ui_url, null)
    ace_dashboard_api = try(module.ace_dashboard[0].dashboard_api_url, null)
    mq_console        = try({ for name, q in module.mq[0].queue_managers : name => q.console_url }, null) # one per queue manager
    ace_designer      = try(module.ace_designer[0].designer_ui_url, null)
    ace_runtime       = try(module.ace_runtime[0].urls, null) # per runtime: api and mcp
    e2e_monitoring    = try(module.e2e_monitoring[0].ui_url, null)

    # API Connect (null until the subsystem reports its endpoints)
    apic_cloud_manager = try(module.api_connect[0].endpoints.management["admin"], null)
    apic_api_manager   = try(module.api_connect[0].endpoints.management["apiManager"], null)
    apic_platform_api  = try(module.api_connect[0].endpoints.management["platformApi"], null)
    apic_devportal     = try(module.api_connect[0].endpoints.devportal["devportalWeb"], null)
    apic_gateway       = try(module.api_connect[0].endpoints.apigateway["gateway"], null)
    apic_fedapim       = try(module.api_connect[0].endpoints.fedapim["uiEndpoint"], null)
    apic_fedapim_admin = try(module.api_connect[0].endpoints.fedapim["adminEndpoint"], null)

    # Event Endpoint Management
    eem_ui                 = try(module.event_endpoint_mgmt[0].ui_url, null)
    eem_gateway_management = try(module.event_endpoint_mgmt[0].gateway_management_url, null)

    # DataPower Gateway
    datapower_webgui = try(module.datapower[0].webgui_url, null)
  }
}

output "datapower_urls" {
  description = "DataPower Gateway route URL per exposed port (webgui, rest-mgmt, rest-proxy, ...)."
  value       = try(module.datapower[0].urls, null)
}

output "datapower_admin_password" {
  description = "DataPower Gateway admin password (tofu output -raw datapower_admin_password)."
  value       = try(module.datapower[0].admin_password, null)
  sensitive   = true
}

output "eem_gateway_endpoints" {
  description = "Event Gateway endpoints (Kafka clients connect to the bootstrap route)."
  value       = try(module.event_endpoint_mgmt[0].gateway_endpoints, null)
}

output "api_connect_admin_password_command" {
  description = "Prints the API Connect Cloud Manager admin password (user: admin)."
  value       = try(module.api_connect[0].cloud_manager_admin_password_command, null)
}

output "platform_ui_admin_credentials_command" {
  description = "Prints the initial Platform UI admin user and password (change it at first login)."
  value       = try(module.platform_ui[0].admin_credentials_command, null)
}

output "mq_queue_managers" {
  description = "Each MQ queue manager: QMGR name, flavor, availability, SVRCONN channels with their SNI hosts, console URL, and Secrets (server TLS; client TLS for mTLS flavors)."
  value       = try(module.mq[0].queue_managers, {})
}

output "mq_admin_password" {
  description = "MQ web console 'admin' password, used when mq.web_console_auth = \"manual\" (generated unless mq_admin_password was set). Show it with: tofu output -raw mq_admin_password"
  value       = var.install_mq ? local.mq_admin_password : null
  sensitive   = true
}

output "e2e_trace_client_token_commands" {
  description = "Per traced namespace: prints the token for the OTel exporter (authorization=Bearer <token>)."
  value       = try(module.e2e_monitoring[0].trace_client_token_commands, {})
}

output "api_connect_endpoints" {
  description = "API Connect endpoints, when installed."
  value       = try(module.api_connect[0].endpoints, null)
}
