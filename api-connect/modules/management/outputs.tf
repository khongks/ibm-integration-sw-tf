output "namespace" {
  description = "Namespace of the management subsystem."
  value       = var.namespace
}

output "management_name" {
  description = "Name of the ManagementCluster CR."
  value       = var.instance_name
}

output "operators_installed" {
  description = "Per operator: true if this module installed it, false if an existing one was reused."
  value       = try(module.operators[0].installed, {})
}

output "endpoints" {
  description = "Endpoints from the ManagementCluster status (name => URL), e.g. Cloud Manager, API Manager, Platform API."
  value       = module.management.endpoints
}

output "admin_password_command" {
  description = "Command that prints the Cloud Manager admin password (user: admin)."
  value       = "oc get secret -n ${var.namespace} ${var.instance_name}-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo"
}
