output "namespace" {
  description = "Namespace of the gateway subsystem."
  value       = var.namespace
}

output "gateway_name" {
  description = "Name of the GatewayCluster CR."
  value       = var.instance_name
}

output "operators_installed" {
  description = "Per operator: true if this module installed it, false if an existing one was reused."
  value       = try(module.operators[0].installed, {})
}

output "endpoints" {
  description = "Endpoints from the GatewayCluster status (name => URL): the API invocation endpoint and the gateway manager (service) endpoint used to register it in Cloud Manager."
  value       = module.gateway.endpoints
}

output "admin_password" {
  description = "DataPower admin password (tofu output -raw admin_password)."
  value       = local.admin_password
  sensitive   = true
}
