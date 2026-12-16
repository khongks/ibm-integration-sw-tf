output "namespace" {
  value = module.devportal.namespace
}

output "devportal_name" {
  value = module.devportal.devportal_name
}

output "operators_installed" {
  value = module.devportal.operators_installed
}

output "endpoints" {
  value = module.devportal.endpoints
}

output "devportal_ui_url" {
  value = module.devportal.devportal_ui_url
}

output "admin_password" {
  value     = module.devportal.admin_password
  sensitive = true
}
