locals {
  eem_endpoints = try(data.kubernetes_resource.eem.object.status.endpoints, [])
  gw_endpoints  = try(data.kubernetes_resource.gateway[0].object.status.endpoints, [])
  eem_endpoint  = { for e in local.eem_endpoints : e.name => e.uri }
}

output "namespace" {
  description = "Namespace of the EEM manager and gateway."
  value       = var.namespace
}

output "instance_name" {
  description = "Name of the EventEndpointManagement CR."
  value       = var.instance_name
}

output "auth_type" {
  description = "Manager login: INTEGRATION_KEYCLOAK (Platform UI Keycloak), LOCAL or OIDC."
  value       = local.auth_type
}

output "operator_installed" {
  description = "true if this module installed (and manages) the operator; false if an existing operator was reused."
  value       = local.install_operator
}

output "catalog_source_name" {
  description = "CatalogSource used by the Subscription. Null when an existing operator was reused."
  value       = local.install_operator ? local.catalog_source_name : null
}

output "ui_url" {
  description = "EEM manager UI URL (status endpoint 'ui')."
  value       = try(local.eem_endpoint["ui"], null)
}

output "gateway_management_url" {
  description = "Manager endpoint that gateways register with (status endpoint 'gateway')."
  value       = try(local.eem_endpoint["gateway"], null)
}

output "endpoints" {
  description = "All endpoints of the manager (name => URL)."
  value       = local.eem_endpoint
}

output "gateway_endpoints" {
  description = "Endpoints of the Event Gateway (Kafka clients connect to the bootstrap route). Empty when install_gateway = false."
  value       = { for e in local.gw_endpoints : e.name => e.uri }
}

output "apic_integration" {
  description = "true when this Event Manager is registered in API Connect as an Event Gateway Service (apic_integration.enabled)."
  value       = local.apic.enabled
}

output "ready" {
  description = "Known only after this module has finished (manager and gateway Running). The root module (../main.tf) passes it as wait_for to modules installed after this one."
  value       = concat(null_resource.wait_for_eem[*].id, null_resource.wait_for_gateway[*].id)
}
