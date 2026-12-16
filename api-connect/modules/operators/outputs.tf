output "ready" {
  description = "Depend on this to wait until every required operator is running."
  value       = { for k, r in null_resource.wait_for_operators : k => r.id }
}

output "installed" {
  description = "Per operator: true if this call installed (and manages) it, false if an existing one was reused."
  value       = local.install
}

output "existing" {
  description = "Per operator: the namespace/deployment found on the cluster at plan time (empty if none)."
  value       = { for k in keys(local.required) : k => local.e[k] }
}

output "pull_secret_ready" {
  description = "Depend on this before creating CRs that pull images."
  value       = try(kubectl_manifest.ibm_entitlement_key[0].uid, "existing")
}
