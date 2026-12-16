locals {
  mon_status    = try(data.kubernetes_resource.monitoring.object.status, {})
  mon_endpoints = try(local.mon_status.endpoints, [])
}

output "namespace" {
  description = "Namespace where end-to-end monitoring is installed."
  value       = var.namespace
}

output "monitoring_name" {
  description = "Name of the Monitoring CR."
  value       = var.instance_name
}

output "operator_installed" {
  description = "true if this module installed (and manages) the operator; false if an existing operator was reused."
  value       = local.install_operator
}

output "existing_operator_csvs" {
  description = "ibm-integration-monitoring CSVs found in the namespace or openshift-operators at plan time."
  value       = local.existing_csvs
}

output "catalog_source_name" {
  description = "CatalogSource used by the Subscription. Null when an existing operator was reused."
  value       = local.install_operator ? local.catalog_source_name : null
}

output "ui_url" {
  description = "End-to-end monitoring UI URL (from the Monitoring status). It's also listed on the Platform UI home page."
  value = try(
    [for e in local.mon_endpoints : e.uri if lower(try(e.type, "")) == "ui"][0],
    [for e in local.mon_endpoints : e.uri if startswith(e.uri, "https://")][0],
    null
  )
}

output "endpoints" {
  description = "All endpoints reported by the Monitoring CR, including the OTel collector. In the UI, Manage > OTel EndPoint shows the collector URL to use."
  value       = local.mon_endpoints
}

output "traces_role" {
  description = "Role in the monitoring namespace that trace clients bind to."
  value       = local.traces_role
}

output "trace_client_token_commands" {
  description = "Per trace-client namespace: prints the service account token for OTEL_EXPORTER_OTLP_HEADERS (authorization=Bearer <token>) or the ACE opentelemetry credential."
  value = {
    for ns, v in var.trace_clients :
    ns => "oc get secret e2em -n ${ns} -o jsonpath='{.data.token}' | base64 -d"
  }
}

output "trace_client_ca_configmaps" {
  description = "Per trace-client namespace: ConfigMap holding the service CA (key service-ca.crt) to mount, e.g. at /var/run/secrets/e2em in a QueueManager."
  value = {
    for ns, v in var.trace_clients : ns => v.ca_configmap_name if v.create_ca_configmap
  }
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat(null_resource.wait_for_monitoring[*].id, [for r in kubectl_manifest.trace_rolebinding : r.id], [for r in kubectl_manifest.trace_token : r.id], [for r in kubectl_manifest.trace_ca : r.id])
}
