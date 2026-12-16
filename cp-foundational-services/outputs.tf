output "namespace" {
  description = "Namespace of the foundational services operator and services."
  value       = var.namespace
}

output "operator_installed" {
  description = "true if this module installed (and manages) the foundational services operator; false if an existing one was reused."
  value       = local.install_operator
}

output "existing_operator_csvs" {
  description = "ibm-common-service-operator CSVs found in the namespace or openshift-operators at plan time."
  value       = local.existing_csvs
}

output "other_instances" {
  description = "ibm-common-service-operator CSVs in other namespaces (other foundational services tenants), as namespace/name."
  value       = local.other_csvs
}

output "catalog_source" {
  description = "CatalogSource used by the Subscription, and whether this module manages it."
  value = {
    name    = var.catalog_source_name
    managed = local.manage_catalog
  }
}

output "operand_request" {
  description = "Name of the OperandRequest created by this module. Null when operands is empty."
  value       = length(var.operands) > 0 ? var.operand_request_name : null
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat(null_resource.wait_for_common_service[*].id, null_resource.wait_for_operands[*].id)
}
