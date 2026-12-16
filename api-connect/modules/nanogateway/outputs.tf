output "namespace" {
  description = "Namespace of the Nano Gateway subsystem."
  value       = var.namespace
}

output "nanogateway_name" {
  description = "Name of the NanoGatewayCluster CR."
  value       = var.instance_name
}

output "operators_installed" {
  description = "Per operator: true if this module installed it, false if an existing one was reused."
  value = merge(try(module.operators[0].installed, {}), {
    datapower_nano = local.install_nano_operator
    valkey         = local.install_valkey_operator
  })
}

output "gateway_domain" {
  description = "Wildcard domain for API invocation (spec.gatewayDomain)."
  value       = local.gateway_domain
}

output "redis_hosts" {
  description = "Redis hosts the Nano Gateway uses."
  value       = local.redis_hosts
}

output "endpoints" {
  description = "Endpoints from the NanoGatewayCluster status (name => URL), e.g. the management endpoint to register in Cloud Manager."
  value       = module.nanogateway.endpoints
}
