locals {
  dashboard_status = try(data.kubernetes_resource.ace_dashboard.object.status, {})
}

output "namespace" {
  description = "Namespace where the ACE operator and Dashboard are installed."
  value       = var.namespace
}

output "dashboard_name" {
  description = "Name of the Dashboard CR."
  value       = var.instance_name
}

output "catalog_source_name" {
  description = "CatalogSource used by the operator Subscription."
  value       = local.catalog_source_name
}

output "dashboard_ui_url" {
  description = "URL of the App Connect Dashboard UI (status.adminUiUrl)."
  value       = try(local.dashboard_status.adminUiUrl, null)
}

output "dashboard_api_url" {
  description = "Base URL of the Dashboard REST API (status.adminApiUrl). Null when enable_api = false."
  value       = try(local.dashboard_status.adminApiUrl, null)
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat(null_resource.wait_for_dashboard[*].id)
}
