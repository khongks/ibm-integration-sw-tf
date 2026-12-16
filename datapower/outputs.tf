locals {
  route_url = {
    for k, r in data.kubernetes_resource.route : k => (
      try(r.object.spec.host, null) == null ? null :
      "${var.routes[k].termination == "none" ? "http" : "https"}://${r.object.spec.host}"
    )
  }
}

output "namespace" {
  description = "Namespace of the DataPowerService."
  value       = var.namespace
}

output "instance_name" {
  description = "Name of the DataPowerService."
  value       = var.instance_name
}

output "operator_installed" {
  description = "true if this module installed (and manages) the operator; false if an existing one that watches the namespace was reused."
  value       = local.install_operator
}

output "existing_operators" {
  description = "DataPower operator CSVs found at plan time: watching = already watch the namespace; others = elsewhere (namespace-scoped)."
  value = {
    watching = local.watching_csvs
    others   = local.other_csvs
  }
}

output "domains" {
  description = "Application domains loaded from config_dir (domain => ConfigMap)."
  value       = local.domain_cm
}

output "urls" {
  description = "Route URL per exposed port (webgui = the DataPower Web GUI, user admin)."
  value       = local.route_url
}

output "webgui_url" {
  description = "DataPower Web GUI (user admin), when routes has webgui."
  value       = try(local.route_url["webgui"], null)
}

output "admin_password" {
  description = "DataPower admin password (tofu output -raw admin_password)."
  value       = local.admin_password
  sensitive   = true
}

output "ready" {
  description = "Known only after the DataPowerService is Ready. The root module (../main.tf) passes it as wait_for to modules installed after this one."
  value       = [null_resource.wait_for_datapower.id, [for r in kubectl_manifest.route : r.id]]
}
