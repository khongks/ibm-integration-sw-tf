locals {
  ar_status    = try(data.kubernetes_resource.asset_repository.object.status, {})
  ar_endpoints = try(local.ar_status.endpoints, [])
}

output "namespace" {
  description = "Namespace of the Automation assets instance."
  value       = var.namespace
}

output "asset_repository" {
  description = "AssetRepository namespace/name."
  value       = "${var.namespace}/${var.instance_name}"
}

output "catalog_source_name" {
  description = "CatalogSource used by the Subscription."
  value       = local.catalog_source_name
}

output "ui_url" {
  description = "Automation assets UI URL, from the instance status. Also reachable from Platform UI."
  value       = try([for e in local.ar_endpoints : e.uri if try(e.type, "") == "UI"][0], try(local.ar_endpoints[0].uri, null))
}

output "endpoints" {
  description = "All endpoints reported by the AssetRepository status."
  value       = local.ar_endpoints
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat(null_resource.wait_for_asset_repository[*].id)
}
