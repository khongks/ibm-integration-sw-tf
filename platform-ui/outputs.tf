locals {
  pn_status    = try(data.kubernetes_resource.platform_navigator.object.status, {})
  pn_endpoints = try(local.pn_status.endpoints, [])
}

output "namespace" {
  description = "Namespace where Platform UI is installed."
  value       = var.namespace
}

output "platform_navigator_name" {
  description = "Name of the PlatformNavigator CR."
  value       = var.instance_name
}

output "operator_installed" {
  description = "true if this module installed (and manages) the Platform UI operator; false if an existing operator was reused."
  value       = local.install_operator
}

output "existing_operator_csvs" {
  description = "ibm-integration-platform-navigator CSVs found in the namespace or openshift-operators at plan time."
  value       = local.existing_csvs
}

output "catalog_source_name" {
  description = "CatalogSource used by the operator Subscription. Null when an existing operator was reused."
  value       = local.install_operator ? local.catalog_source_name : null
}

output "platform_ui_url" {
  description = "Platform UI URL, from the PlatformNavigator status."
  value = try(
    [for e in local.pn_endpoints : e.uri if try(e.type, "") == "UI"][0],
    [for e in local.pn_endpoints : e.uri if startswith(e.uri, "https://")][0],
    null
  )
}

output "endpoints" {
  description = "All endpoints reported by the PlatformNavigator."
  value       = local.pn_endpoints
}

output "admin_credentials_command" {
  description = "Prints the initial admin user and password (Keycloak 'integration-admin'); you must change the password at first login."
  value       = "oc get secret integration-admin-initial-temporary-credentials -n ${local.keycloak_namespace} -o go-template='{{range $k,$v := .data}}{{$k}}: {{$v | base64decode}}{{\"\\n\"}}{{end}}'"
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat(null_resource.wait_for_platform_ui[*].id)
}

output "keycloak_namespace" {
  description = "Namespace of the Platform UI Keycloak and the integration-admin-initial-temporary-credentials Secret (ibm-common-services when cluster-scoped)."
  value       = local.keycloak_namespace
}
