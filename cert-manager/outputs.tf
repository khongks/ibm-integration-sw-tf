output "operator_installed" {
  description = "true if this module installed (and manages) the cert-manager operator; false if an existing cert-manager was reused."
  value       = local.install_operator
}

output "existing_cert_manager" {
  description = "cert-manager found at plan time: CSVs (namespace/name) and the namespace of cert-manager-webhook."
  value = {
    csvs              = local.existing_csvs
    webhook_namespace = local.existing.webhook_ns
    crds_present      = local.existing.crd != ""
  }
}

output "operator_namespace" {
  description = "Namespace of the operator this module installed. Null when an existing cert-manager was reused."
  value       = local.install_operator ? var.operator_namespace : null
}

output "cert_manager_namespace" {
  description = "Namespace where cert-manager (controller, webhook, cainjector) runs."
  value       = local.webhook_namespace
}

output "cluster_issuer" {
  description = "Name of the self-signed ClusterIssuer (created here, or already present). Null when create_cluster_issuer = false."
  value       = var.create_cluster_issuer ? var.cluster_issuer_name : null
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat(null_resource.wait_for_cert_manager[*].id, kubectl_manifest.cluster_issuer[*].id)
}
