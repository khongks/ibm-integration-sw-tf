output "namespace" {
  description = "Namespace of the analytics subsystem."
  value       = var.namespace
}

output "analytics_name" {
  description = "Name of the AnalyticsCluster CR (the analyticsRef for devportal and fedapim)."
  value       = var.instance_name
}

output "operators_installed" {
  description = "Per operator: true if this module installed it, false if an existing one was reused."
  value       = try(module.operators[0].installed, {})
}

output "endpoints" {
  description = "Endpoints from the AnalyticsCluster status (name => URL), e.g. the ingestion (ai) endpoint to register in Cloud Manager."
  value       = module.analytics.endpoints
}
