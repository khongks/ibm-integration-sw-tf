output "status" {
  description = "The CR status once Ready."
  value       = try(data.kubernetes_resource.cr.object.status, {})
}

output "endpoints" {
  description = "status.endpoints as a map of name => uri."
  value       = { for e in try(data.kubernetes_resource.cr.object.status.endpoints, []) : e.name => e.uri }
}
