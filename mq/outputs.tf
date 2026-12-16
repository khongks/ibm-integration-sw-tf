output "namespace" {
  description = "Namespace where IBM MQ is installed."
  value       = var.namespace
}

output "queue_manager" {
  description = "Name of the first QueueManager CR (kept for single-queue-manager callers; see queue_managers)."
  value       = keys(local.qm)[0]
}

output "queue_managers" {
  description = "Every queue manager: QMGR name, flavor, availability, SVRCONN channels with their SNI hosts, console URL, and the client certificate Secret (mTLS flavors)."
  value = {
    for name, q in local.qm : name => {
      qm_name            = q.qm_name
      flavor             = q.flavor
      availability_type  = q.availability_type
      channels           = { for k, r in local.sni_routes : r.channel => r.sni_hostname if r.qm == name }
      console_url        = "https://${name}-ibm-mq-web-${var.namespace}.${var.cluster_ingress_domain}/ibmmq/console/"
      tls_secret         = "${name}-tls"
      client_cert_secret = q.client_cert ? "${name}-client-tls" : null
    }
  }
}

output "ready" {
  description = "Known only after this module has finished (its final readiness wait). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = concat([for r in null_resource.wait_for_queue_manager : r.id], [for r in kubectl_manifest.sni_route : r.id])
}

output "console_url" {
  description = "MQ web console URL of the first queue manager (see queue_managers for all)."
  value       = "https://${keys(local.qm)[0]}-ibm-mq-web-${var.namespace}.${var.cluster_ingress_domain}/ibmmq/console/"
}

output "namespace_ready" {
  description = "Known once the namespace exists (created here or not). The root module (../main.tf) passes it to ../e2e-monitoring, whose trace-client objects go in this namespace, so e2e monitoring can be installed before queue managers that trace to it."
  value       = concat([for n in kubernetes_namespace_v1.mq : n.id], [var.namespace])
}

output "e2e_monitoring" {
  description = "Queue managers sending OpenTelemetry traces to end-to-end monitoring, and the collector endpoint. null = none."
  value = local.e2em ? {
    queue_managers = local.e2em_qms
    endpoint       = local.e2em_endpoint
  } : null
}
