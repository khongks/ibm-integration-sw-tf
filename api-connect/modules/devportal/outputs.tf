output "namespace" {
  description = "Namespace of the Developer Portal."
  value       = var.namespace
}

output "devportal_name" {
  description = "Name of the DevPortalCluster CR."
  value       = var.instance_name
}

output "operators_installed" {
  description = "Per operator: true if this module installed it, false if an existing one was reused."
  value       = try(module.operators[0].installed, {})
}

output "endpoints" {
  description = "Endpoints from the DevPortalCluster status (name => URL): devportalWeb (UI) and devportalAdmin (API)."
  value       = module.devportal.endpoints
}

output "devportal_ui_url" {
  description = "Developer Portal UI URL."
  value       = try(module.devportal.endpoints["devportalWeb"], null)
}

output "admin_password" {
  description = "Developer Portal admin password (tofu output -raw admin_password)."
  value       = local.admin_password
  sensitive   = true
}
