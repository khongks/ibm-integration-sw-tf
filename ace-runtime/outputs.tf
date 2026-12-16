locals {
  ir_endpoints = {
    for name, d in data.kubernetes_resource.integration_runtime : name => try(d.object.status.endpoints, [])
  }
  # Endpoints by their status name ("http endpoint", "https endpoint",
  # "MCP Runtime endpoint"); an https:// one is not necessarily the API.
  ir_url = {
    for name, eps in local.ir_endpoints : name => {
      http  = try([for e in eps : e.uri if lower(e.name) == "http endpoint"][0], null)
      https = try([for e in eps : e.uri if lower(e.name) == "https endpoint"][0], null)
      mcp   = try([for e in eps : e.uri if strcontains(lower(e.name), "mcp")][0], null)
    }
  }
}

output "runtimes" {
  description = "Every IntegrationRuntime: namespace/name, built commit, BAR name and URL, HTTP(S) endpoints, and its tracing Configurations."
  value = {
    for name, r in local.rt : name => {
      integration_runtime = "${var.namespace}/${name}"
      git_url             = r.git_url
      git_commit          = local.bar[name].git_commit
      bar_name            = "${local.bar_name[name]}.bar"
      bar_url             = local.bar_url[name]
      http_url            = try(local.ir_url[name].http, null)
      https_url           = try(local.ir_url[name].https, null)
      mcp_url             = try(local.ir_url[name].mcp, null)
      endpoints           = local.ir_endpoints[name]
      e2e_configurations  = local.e2em_config_names[name]
    }
  }
}

output "urls" {
  description = "Per runtime: api (the HTTPS endpoint of its flows) and mcp (the MCP Runtime endpoint), from its IntegrationRuntime status."
  value = {
    for name, _ in local.rt : name => {
      api = try(local.ir_url[name].https, null)
      mcp = try(local.ir_url[name].mcp, null)
    }
  }
}

output "ready" {
  description = "Known only after this module has finished (its final readiness waits). The root module (../main.tf) passes it as wait_for to the modules installed after this one."
  value       = [for r in null_resource.wait_for_runtime : r.id]
}

output "e2e_monitoring" {
  description = "End-to-end monitoring tracing: the OTLP endpoint and the runtimes that trace (null when none does)."
  value = local.e2em ? {
    endpoint = local.e2em_endpoint
    runtimes = keys(local.e2em_rt)
  } : null
}
