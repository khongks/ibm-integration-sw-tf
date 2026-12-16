output "namespace" {
  value = module.nanogateway.namespace
}

output "nanogateway_name" {
  value = module.nanogateway.nanogateway_name
}

output "operators_installed" {
  value = module.nanogateway.operators_installed
}

output "gateway_domain" {
  value = module.nanogateway.gateway_domain
}

output "redis_hosts" {
  value = module.nanogateway.redis_hosts
}

output "endpoints" {
  value = module.nanogateway.endpoints
}
