output "done" {
  description = "Depend on this to wait until the configuration has run."
  value       = null_resource.configure.id
}

output "steps" {
  description = "Steps that ran."
  value       = var.steps
}
