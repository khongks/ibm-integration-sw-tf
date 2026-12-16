output "namespace" {
  description = "Namespace of every subsystem."
  value       = var.namespace
}

output "installed" {
  description = "Which subsystems this configuration manages."
  value       = local.enabled
}

output "operators_installed" {
  description = "Per operator: true if this configuration installed it, false if an existing one was reused."
  value       = try(module.operators[0].installed, {})
}

output "endpoints" {
  description = "Endpoints per subsystem (name => URL). Register gateway, nano gateway, analytics and portal in Cloud Manager."
  value = {
    management  = try(module.management[0].endpoints, null)
    apigateway  = try(module.apigateway[0].endpoints, null)
    analytics   = try(module.analytics[0].endpoints, null)
    devportal   = try(module.devportal[0].endpoints, null)
    fedapim     = try(module.fedapim[0].endpoints, null)
    nanogateway = try(module.nanogateway[0].endpoints, null)
  }
}

output "cloud_manager_admin_password_command" {
  description = "Prints the Cloud Manager admin password (user: admin)."
  value       = try(module.management[0].admin_password_command, null)
}

output "gateway_admin_password" {
  description = "DataPower admin password (tofu output -raw gateway_admin_password)."
  value       = try(module.apigateway[0].admin_password, null)
  sensitive   = true
}

output "devportal_admin_password" {
  description = "Developer Portal admin password (tofu output -raw devportal_admin_password)."
  value       = try(module.devportal[0].admin_password, null)
  sensitive   = true
}

output "post_install_steps" {
  description = "Post-install steps run by this configuration (empty when install_post_install = false)."
  value       = try(module.post_install[0].steps, [])
}

output "fedapim_post_install_steps" {
  description = "API control plane step run by this configuration (empty when install_fedapim_post_install = false)."
  value       = try(module.fedapim_post_install[0].steps, [])
}

output "ready" {
  description = "Known only after every subsystem is Running and post-install (if enabled) has run. The root module passes it to modules that configure API Connect after it (Event Endpoint Management's apic_integration)."
  value = [
    module.management[*].endpoints, module.apigateway[*].endpoints, module.analytics[*].endpoints,
    module.devportal[*].endpoints, module.fedapim[*].endpoints, module.nanogateway[*].endpoints,
    module.post_install[*].done, module.fedapim_post_install[*].done,
  ]
}

output "operators_ready" {
  description = "Known only after the API Connect operators (including its namespace-scoped DataPower operator) are installed. The root module passes it to ../datapower when that shares the API Connect namespace."
  value       = module.operators[*].ready
}
