output "namespace" {
  description = "Namespace of the Federated API Management subsystem."
  value       = var.namespace
}

output "fam_name" {
  description = "Name of the FederatedAPIManagementCluster CR."
  value       = var.instance_name
}

output "operators_installed" {
  description = "Per operator: true if this module installed it, false if an existing one was reused."
  value       = try(module.operators[0].installed, {})
}

output "endpoints" {
  description = "Endpoints from the FederatedAPIManagementCluster status (name => URL): the UI and the admin endpoint used by runtimes."
  value       = module.fam.endpoints
}
