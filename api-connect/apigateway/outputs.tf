output "namespace" {
  value = module.apigateway.namespace
}

output "gateway_name" {
  value = module.apigateway.gateway_name
}

output "operators_installed" {
  value = module.apigateway.operators_installed
}

output "endpoints" {
  value = module.apigateway.endpoints
}

output "admin_password" {
  value     = module.apigateway.admin_password
  sensitive = true
}
