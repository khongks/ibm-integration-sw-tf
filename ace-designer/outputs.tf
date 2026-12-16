locals {
  designer_status    = try(data.kubernetes_resource.ace_designer.object.status, {})
  designer_endpoints = try(local.designer_status.endpoints, [])
}

output "namespace" {
  description = "Namespace where Designer is installed."
  value       = var.namespace
}

output "designer_name" {
  description = "Name of the DesignerAuthoring CR."
  value       = var.instance_name
}

output "operator_installed" {
  description = "true if this module installed (and manages) the IBM App Connect operator; false if an existing operator was reused."
  value       = local.install_operator
}

output "existing_operator_csvs" {
  description = "ibm-appconnect CSVs found in the namespace or openshift-operators at plan time."
  value       = local.existing_csvs
}

output "catalog_source_name" {
  description = "CatalogSource used by the operator Subscription. Null when an existing operator was reused."
  value       = local.install_operator ? local.catalog_source_name : null
}

output "designer_ui_url" {
  description = "URL of the App Connect Designer UI, from the DesignerAuthoring status."
  value = try(
    local.designer_status.uiUrl,
    [for e in local.designer_endpoints : e.uri if startswith(e.uri, "https://")][0],
    null
  )
}

output "endpoints" {
  description = "All endpoints reported by the DesignerAuthoring."
  value       = local.designer_endpoints
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat(null_resource.wait_for_designer[*].id)
}
