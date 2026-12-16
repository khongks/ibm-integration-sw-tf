##############################################################################
# Providers
##############################################################################

terraform {
  required_providers {
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = ">= 1.14.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.20.0"
    }
    http = {
      source  = "hashicorp/http"
      version = ">= 3.4.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.0.0"
    }
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0.0"
    }
  }
}

locals {
  # Where the operator Subscription lives. Cluster-scoped when it isn't the
  # instance namespace (openshift-operators has the global OperatorGroup).
  op_ns          = coalesce(var.operator_namespace, var.namespace)
  cluster_scoped = local.op_ns != var.namespace

  # Expanded so the local-exec scripts use the same cluster as the providers.
  kubeconfig = pathexpand(var.kubeconfig_path)

  # The CatalogSource name from the fetched YAML, unless overridden.
  catalog_docs = [
    for d in split("---", data.http.catalog_sources.response_body) :
    trimspace(d) if trimspace(d) != ""
  ]
  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([for d in local.catalog_docs : yamldecode(d).metadata.name if try(yamldecode(d).kind, "") == "CatalogSource"]), null),
    "ibmmq-operator-catalogsource"
  )
}

moved {
  from = kubernetes_namespace_v1.mq
  to   = kubernetes_namespace_v1.mq[0]
}

moved {
  from = kubernetes_secret_v1.ibm_entitlement_key
  to   = kubernetes_secret_v1.ibm_entitlement_key[0]
}

moved {
  from = kubectl_manifest.operatorgroup
  to   = kubectl_manifest.operatorgroup[0]
}

##############################################################################
# 1. CatalogSource — fetch and apply from GitHub
#    Equivalent to: kubectl apply -f <url>
##############################################################################

data "http" "catalog_sources" {
  url = var.catalog_sources_url
}

resource "kubectl_manifest" "add_catalog_source" {
  depends_on = [terraform_data.wait_for]
  for_each = {
    for idx, doc in [
      for d in split("---", data.http.catalog_sources.response_body) :
      trimspace(d) if trimspace(d) != ""
    ] : idx => doc
  }

  yaml_body = each.value
}

resource "null_resource" "wait_for_catalog" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.add_catalog_source]

  # Re-run when the catalog changes (e.g. a CASE upgrade).
  triggers = {
    catalog = var.catalog_sources_url
  }

  provisioner "local-exec" {
    command     = <<-EOT
      echo "Waiting for IBM MQ CatalogSource to become ready..."
      for i in $(seq 1 20); do
        STATUS=$(oc get catalogsource ${local.catalog_source_name} \
          -n openshift-marketplace \
          -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null || true)
        echo "Attempt $i: CatalogSource state = $STATUS"
        if [ "$STATUS" = "READY" ]; then
          echo "CatalogSource is ready."
          exit 0
        fi
        sleep 15
      done
      echo "Timed out waiting for CatalogSource."
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
  }
}

##############################################################################
# 2. Namespace
##############################################################################

resource "kubernetes_namespace_v1" "mq" {
  count      = var.create_namespace ? 1 : 0
  depends_on = [terraform_data.wait_for]
  metadata {
    name = var.namespace
    labels = {
      "kubernetes.io/metadata.name" = var.namespace
    }
  }

  # OLM and OpenShift add their own labels and annotations.
  lifecycle {
    ignore_changes = [metadata[0].annotations, metadata[0].labels]
  }
}

##############################################################################
# IBM Entitlement Key — image pull secret for cp.icr.io
##############################################################################

resource "kubernetes_secret_v1" "ibm_entitlement_key" {
  count      = var.create_pull_secret ? 1 : 0
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.mq]

  metadata {
    name      = "ibm-entitlement-key"
    namespace = var.namespace
  }

  type = "kubernetes.io/dockerconfigjson"

  data = {
    ".dockerconfigjson" = jsonencode({
      auths = {
        "cp.icr.io" = {
          username = "cp"
          password = var.entitlement_key
          auth     = base64encode("cp:${var.entitlement_key}")
        }
      }
    })
  }
}

##############################################################################
# OperatorGroup — limits the operator to the target namespace
##############################################################################

resource "kubectl_manifest" "operatorgroup" {
  count      = var.create_operator_group && !local.cluster_scoped ? 1 : 0
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.mq]

  yaml_body = <<-YAML
    apiVersion: operators.coreos.com/v1
    kind: OperatorGroup
    metadata:
      name: ${var.namespace}-og
      namespace: ${var.namespace}
    spec:
      targetNamespaces:
        - ${var.namespace}
  YAML
}

##############################################################################
# 3. Subscription — installs the IBM MQ operator from the IBM Operator Catalog
##############################################################################

resource "kubectl_manifest" "subscription" {
  depends_on = [
    terraform_data.wait_for,
    kubectl_manifest.operatorgroup,
    null_resource.wait_for_catalog,
  ]

  yaml_body = <<-YAML
    apiVersion: operators.coreos.com/v1alpha1
    kind: Subscription
    metadata:
      name: ibm-mq
      namespace: ${local.op_ns}
      labels:
        backup.integration.ibm.com/component: subscription
    spec:
      channel: ${var.channel}
      installPlanApproval: Automatic
      name: ibm-mq
      source: ${local.catalog_source_name}
      sourceNamespace: openshift-marketplace
  YAML
}

resource "null_resource" "wait_for_csv" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.subscription]

  # Re-run on an operator upgrade, so the QueueManager waits for the new operator.
  triggers = {
    catalog = var.catalog_sources_url
    channel = var.channel
  }

  provisioner "local-exec" {
    command     = <<-EOT
      echo "Waiting for the ibm-mq Subscription to install its CSV (channel ${var.channel})..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        STATE=$(kubectl get subscriptions.operators.coreos.com ibm-mq -n ${local.op_ns} -o jsonpath='{.status.state}' 2>/dev/null || true)
        CUR=$(kubectl get subscriptions.operators.coreos.com ibm-mq -n ${local.op_ns} -o jsonpath='{.status.currentCSV}' 2>/dev/null || true)
        INST=$(kubectl get subscriptions.operators.coreos.com ibm-mq -n ${local.op_ns} -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
        # Channel head in our catalog. On an upgrade OLM can step through
        # intermediate CSVs (e.g. 4.0.6 -> 4.1.0 -> 4.1.1) and briefly report
        # AtLatestKnown on one of them; wait for the head itself.
        HEAD=$(kubectl get packagemanifest -n openshift-marketplace -l catalog=${local.catalog_source_name} \
          -o jsonpath='{.items[?(@.metadata.name=="ibm-mq")].status.channels[?(@.name=="${var.channel}")].currentCSV}' 2>/dev/null || true)
        PHASE=""
        [ -n "$INST" ] && PHASE=$(kubectl get csv "$INST" -n ${local.op_ns} -o jsonpath='{.status.phase}' 2>/dev/null || true)
        echo "Attempt $i: state=$STATE head=$HEAD currentCSV=$CUR installedCSV=$INST phase=$PHASE"
        if [ "$STATE" = "AtLatestKnown" ] && [ -n "$INST" ] && [ "$INST" = "$CUR" ] && [ "$INST" = "$HEAD" ] && [ "$PHASE" = "Succeeded" ]; then
          echo "CSV $INST is ready."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out waiting for the ibm-mq CSV."
      kubectl get subscriptions.operators.coreos.com ibm-mq -n ${local.op_ns} -o jsonpath='{range .status.conditions[*]}{.type}={.status}: {.message}{"\n"}{end}' 2>/dev/null || true
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
  }
}

##############################################################################
# 4. Queue managers: resolve each one's flavor and settings
#
# A flavor is a folder: config.mqsc, optional qm.ini (else flavors/default/qm.ini)
# and optional flavor.json { "base": "...", "vars": {...}, "settings": {...} }.
# "base" names another flavor: its config.mqsc and qm.ini are used where this
# folder has none, and its vars and settings are merged under this one's.
# Precedence: var.queue_managers entry > flavor.json settings > base flavor's
# settings > module variable.
##############################################################################

locals {
  # Every field of a var.queue_managers entry, unset.
  qm_unset = {
    flavor            = null, mqsc_file = null, ini_file = null, mqsc_vars = null, channel_name = null,
    sni_channels      = null, client_cert = null, mq_version = null, license = null, license_use = null,
    availability_type = null, storage_class = null, storage_type = null, storage_size = null,
    e2e_monitoring    = null,
  }
  qm_input = {
    for name, q in var.queue_managers : name => merge(local.qm_unset, q)
  }

  qm_flavor = {
    for name, q in local.qm_input : name => {
      name = coalesce(q.flavor, var.flavor)
      dir  = strcontains(coalesce(q.flavor, var.flavor), "/") ? coalesce(q.flavor, var.flavor) : "${path.module}/flavors/${coalesce(q.flavor, var.flavor)}"
    }
  }
  qm_flavor_own = {
    for name, f in local.qm_flavor : name =>
    jsondecode(fileexists("${f.dir}/flavor.json") ? file("${f.dir}/flavor.json") : "{}")
  }
  # Base flavor folder (flavor.json "base"), resolved like a flavor name; null = none.
  qm_flavor_base = {
    for name, j in local.qm_flavor_own : name => (
      try(j.base, null) == null ? null : (strcontains(j.base, "/") ? j.base : "${path.module}/flavors/${j.base}")
    )
  }
  qm_flavor_base_json = {
    for name, b in local.qm_flavor_base : name =>
    b != null && fileexists("${coalesce(b, ".")}/flavor.json") ? jsondecode(file("${b}/flavor.json")) : {}
  }
  # The flavor's flavor.json with its base's vars and settings merged under it.
  qm_flavor_json = {
    for name, j in local.qm_flavor_own : name => merge(j, {
      vars     = merge(try(local.qm_flavor_base_json[name].vars, {}), try(j.vars, {}))
      settings = merge(try(local.qm_flavor_base_json[name].settings, {}), try(j.settings, {}))
    })
  }
  # config.mqsc / qm.ini: the flavor's own, else its base's (else flavors/default/qm.ini).
  qm_flavor_file = {
    for name, f in local.qm_flavor : name => {
      for fn in ["config.mqsc", "qm.ini"] : fn => (
        fileexists("${f.dir}/${fn}") ? "${f.dir}/${fn}" : (
          local.qm_flavor_base[name] != null && fileexists("${coalesce(local.qm_flavor_base[name], ".")}/${fn}") ? "${local.qm_flavor_base[name]}/${fn}" : (
            fn == "qm.ini" ? "${path.module}/flavors/default/qm.ini" : "${f.dir}/${fn}"
          )
        )
      )
    }
  }

  qm_settings = {
    for name, q in local.qm_input : name => {
      qm_name           = upper(replace(name, "-", "_"))
      flavor            = local.qm_flavor[name].name
      mq_version        = coalesce(q.mq_version, try(local.qm_flavor_json[name].settings.mq_version, null), var.mq_version)
      license           = coalesce(q.license, try(local.qm_flavor_json[name].settings.license, null), var.license)
      license_use       = coalesce(q.license_use, try(local.qm_flavor_json[name].settings.license_use, null), var.license_use)
      availability_type = coalesce(q.availability_type, try(local.qm_flavor_json[name].settings.availability_type, null), var.availability_type)
      storage_class     = coalesce(q.storage_class, try(local.qm_flavor_json[name].settings.storage_class, null), var.storage_class)
      storage_type      = coalesce(q.storage_type, try(local.qm_flavor_json[name].settings.storage_type, null), var.storage_type)
      storage_size      = coalesce(q.storage_size, try(local.qm_flavor_json[name].settings.storage_size, null), var.storage_size)
      client_cert       = q.client_cert != null ? q.client_cert : try(tobool(local.qm_flavor_json[name].settings.client_cert), false)
      sni_channels      = q.sni_channels != null ? q.sni_channels : try(tolist(local.qm_flavor_json[name].settings.sni_channels), var.sni_channels)
      e2e_monitoring    = q.e2e_monitoring != null ? q.e2e_monitoring : try(tobool(local.qm_flavor_json[name].settings.e2e_monitoring), false)

      mqsc_path = q.mqsc_file != null ? q.mqsc_file : local.qm_flavor_file[name]["config.mqsc"]
      ini_path  = q.ini_file != null ? q.ini_file : local.qm_flavor_file[name]["qm.ini"]
      template_vars = merge(
        try(local.qm_flavor_json[name].vars, {}),
        coalesce(q.mqsc_vars, {}),
        {
          instance_name = name
          qm_name       = upper(replace(name, "-", "_"))
          namespace     = var.namespace
          channel_name  = coalesce(q.channel_name, try(local.qm_flavor_json[name].settings.channel_name, null), "${upper(replace(name, "-", ""))}CHL")
        },
      )
    }
  }

  qm_mqsc = { for name, s in local.qm_settings : name => templatefile(s.mqsc_path, s.template_vars) }
  qm_ini  = { for name, s in local.qm_settings : name => templatefile(s.ini_path, s.template_vars) }

  # SVRCONN channels DEFINEd in each queue manager's MQSC.
  qm_svrconn = {
    for name, mqsc in local.qm_mqsc : name => distinct([
      for m in regexall("(?im)^\\s*DEFINE\\s+CHANNEL\\(\\s*'?([^)'\\s]+)'?\\s*\\)\\s+CHLTYPE\\(\\s*SVRCONN\\s*\\)", mqsc) : upper(m[0])
    ])
  }

  qm = {
    for name, s in local.qm_settings : name => merge(s, {
      sni_channels = s.sni_channels != null ? s.sni_channels : local.qm_svrconn[name]
    })
  }
}

##############################################################################
# 5. ConfigMaps: MQSC and INI applied to each queue manager at startup
##############################################################################

resource "kubernetes_config_map_v1" "mq_mqsc" {
  for_each   = local.qm
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.mq]

  metadata {
    name      = "${each.key}-mqsc"
    namespace = var.namespace
  }

  data = {
    "config.mqsc" = local.qm_mqsc[each.key]
  }

  lifecycle {
    precondition {
      condition     = alltrue([for ch in local.qm_svrconn[each.key] : length(ch) <= 20])
      error_message = "Queue manager ${each.key} (flavor ${each.value.flavor}): MQ channel names are at most 20 characters: ${join(", ", [for ch in local.qm_svrconn[each.key] : ch if length(ch) > 20])}. Set a shorter channel_name for it."
    }
  }
}

resource "kubernetes_config_map_v1" "mq_ini" {
  for_each   = local.qm
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.mq]

  metadata {
    name      = "${each.key}-ini"
    namespace = var.namespace
  }

  data = {
    "qm.ini" = local.qm_ini[each.key]
  }
}

resource "kubernetes_config_map_v1" "mq_webuser" {
  for_each   = local.qm
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.mq]

  metadata {
    name      = "${each.key}-webuser"
    namespace = var.namespace
  }

  data = {
    "mqwebuser.xml" = <<-XML
      <?xml version="1.0" encoding="UTF-8"?>
      <server>
        <featureManager>
          <feature>appSecurity-2.0</feature>
          <feature>basicAuthenticationMQ-1.0</feature>
        </featureManager>
        <enterpriseApplication id="com.ibm.mq.console">
          <application-bnd>
            <security-role name="MQWebAdmin">
              <group name="MQWebAdminGroup" realm="defaultRealm"/>
            </security-role>
          </application-bnd>
        </enterpriseApplication>
        <basicRegistry id="basic" realm="defaultRealm">
          <user name="admin" password="${var.mq_admin_password}"/>
          <group name="MQWebAdminGroup">
            <member name="admin"/>
          </group>
        </basicRegistry>
%{if var.mq_agent != null~}
        <variable name="agentHostname" value="${var.mq_agent.hostname}"/>
        <variable name="agentAPIKey" value="${var.mq_agent.api_key}"/>
%{endif~}
      </server>
    XML
  }
}

##############################################################################
# 6. TLS Certificates
#    - One self-signed CA for the namespace, "<namespace> MQ CA" (clients
#      trust a single ca.crt for every queue manager)
#    - Per queue manager: a server certificate signed by the CA (also used for
#      Native HA replication), and with client_cert a client certificate
#      (CN=<instance>-client) for mutual TLS
##############################################################################

resource "tls_private_key" "ca" {
  depends_on = [terraform_data.wait_for]
  algorithm  = "RSA"
  rsa_bits   = 4096
}

resource "tls_self_signed_cert" "ca" {
  depends_on      = [terraform_data.wait_for]
  private_key_pem = tls_private_key.ca.private_key_pem

  subject {
    common_name  = "${var.namespace} MQ CA"
    organization = var.tls_org
  }

  validity_period_hours = var.tls_validity_hours
  is_ca_certificate     = true

  # A CA made before this name (it was "<instance_name> CA", e.g. "qm1 CA")
  # is kept: replacing it would re-issue every queue manager certificate,
  # and clients would have to trust a new ca.crt. Taint it to rename it.
  lifecycle {
    ignore_changes = [subject]
  }

  allowed_uses = [
    "cert_signing",
    "crl_signing",
    "key_encipherment",
    "digital_signature",
  ]
}

resource "tls_private_key" "qmgr" {
  for_each   = local.qm
  depends_on = [terraform_data.wait_for]
  algorithm  = "RSA"
  rsa_bits   = 4096
}

resource "tls_cert_request" "qmgr" {
  for_each        = local.qm
  depends_on      = [terraform_data.wait_for]
  private_key_pem = tls_private_key.qmgr[each.key].private_key_pem

  subject {
    common_name  = each.key
    organization = var.tls_org
  }

  dns_names = [
    each.key,
    "${each.key}.${var.namespace}",
    "${each.key}.${var.namespace}.svc",
    "${each.key}.${var.namespace}.svc.cluster.local",
  ]
}

resource "tls_locally_signed_cert" "qmgr" {
  for_each           = local.qm
  depends_on         = [terraform_data.wait_for]
  cert_request_pem   = tls_cert_request.qmgr[each.key].cert_request_pem
  ca_private_key_pem = tls_private_key.ca.private_key_pem
  ca_cert_pem        = tls_self_signed_cert.ca.cert_pem

  validity_period_hours = var.tls_validity_hours

  allowed_uses = [
    "key_encipherment",
    "digital_signature",
    "server_auth",
    "client_auth",
  ]
}

# Secret consumed by the QueueManager CR as pki.keys / pki.trust (and Native HA tls)
resource "kubernetes_secret_v1" "mq_tls" {
  for_each   = local.qm
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.mq]

  metadata {
    name      = "${each.key}-tls"
    namespace = var.namespace
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_locally_signed_cert.qmgr[each.key].cert_pem
    "tls.key" = tls_private_key.qmgr[each.key].private_key_pem
    "ca.crt"  = tls_self_signed_cert.ca.cert_pem
  }
}

locals {
  qm_with_client_cert = { for name, q in local.qm : name => q if q.client_cert }
}

resource "tls_private_key" "client" {
  for_each   = local.qm_with_client_cert
  depends_on = [terraform_data.wait_for]
  algorithm  = "RSA"
  rsa_bits   = 4096
}

resource "tls_cert_request" "client" {
  for_each        = local.qm_with_client_cert
  depends_on      = [terraform_data.wait_for]
  private_key_pem = tls_private_key.client[each.key].private_key_pem

  subject {
    common_name  = "${each.key}-client"
    organization = var.tls_org
  }
}

resource "tls_locally_signed_cert" "client" {
  for_each           = local.qm_with_client_cert
  depends_on         = [terraform_data.wait_for]
  cert_request_pem   = tls_cert_request.client[each.key].cert_request_pem
  ca_private_key_pem = tls_private_key.ca.private_key_pem
  ca_cert_pem        = tls_self_signed_cert.ca.cert_pem

  validity_period_hours = var.tls_validity_hours
  allowed_uses          = ["key_encipherment", "digital_signature", "client_auth"]
}

resource "kubernetes_secret_v1" "client_tls" {
  for_each   = local.qm_with_client_cert
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.mq]

  metadata {
    name      = "${each.key}-client-tls"
    namespace = var.namespace
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_locally_signed_cert.client[each.key].cert_pem
    "tls.key" = tls_private_key.client[each.key].private_key_pem
    "ca.crt"  = tls_self_signed_cert.ca.cert_pem
  }
}

##############################################################################
# 6b. End-to-end monitoring (queue managers with e2e_monitoring, e.g. flavor
#     "e2em"): OpenTelemetry traces to the e2e monitoring OTel collector, as in
#     the docs "Configuring Queue manager tracing for end-to-end monitoring".
#     ../e2e-monitoring must list this namespace in trace_clients: it creates
#     the token Secret (e2e_token_secret) and the CA ConfigMap (e2e_ca_configmap,
#     OpenShift service CA). The token reaches the pod through secretKeyRef,
#     never through Terraform; only its hash is read, to restart the queue
#     manager when it changes.
##############################################################################

locals {
  e2em_qms = [for name, q in local.qm : name if q.e2e_monitoring]
  e2em     = length(local.e2em_qms) > 0
}

resource "terraform_data" "e2e_wait_for" {
  input = var.e2e_wait_for
}

data "external" "e2em" {
  count      = local.e2em ? 1 : 0
  depends_on = [terraform_data.wait_for, terraform_data.e2e_wait_for, kubernetes_namespace_v1.mq]

  program = ["env",
    "KUBECONFIG=${local.kubeconfig}",
    "NS=${var.namespace}",
    "MON_NS=${var.e2e_monitoring_namespace}",
    "MON_NAME=${var.e2e_monitoring_instance}",
    "ENDPOINT=${coalesce(var.e2e_otel_endpoint, "-")}",
    "TOKEN_SECRET=${var.e2e_token_secret}",
    "CA_CONFIGMAP=${var.e2e_ca_configmap}",
    "/bin/bash", "-c", <<-EOT
      set -u
      EP="$ENDPOINT"
      if [ "$EP" = "-" ]; then
        EP=$(kubectl get monitorings.integration.ibm.com "$MON_NAME" -n "$MON_NS" \
          -o jsonpath='{.status.endpoints[?(@.name=="grpcs")].uri}' 2>/dev/null || true)
      fi
      TOK=$(kubectl get secret "$TOKEN_SECRET" -n "$NS" -o jsonpath='{.data.token}' 2>/dev/null || true)
      CA=$(kubectl get configmap "$CA_CONFIGMAP" -n "$NS" -o jsonpath='{.data.service-ca\.crt}' 2>/dev/null || true)
      h() { if [ -n "$1" ]; then printf '%s' "$1" | shasum -a 256 | cut -c1-16; fi; }
      printf '{"endpoint":"%s","token_sha":"%s","ca_present":"%s"}' "$EP" "$(h "$TOK")" "$([ -n "$CA" ] && echo yes)"
    EOT
  ]
}

locals {
  e2em_endpoint  = try(data.external.e2em[0].result.endpoint, "")
  e2em_token_sha = try(data.external.e2em[0].result.token_sha, "")
}

##############################################################################
# 7. QueueManager CRs
##############################################################################

resource "kubectl_manifest" "queue_manager" {
  for_each = local.qm
  depends_on = [
    terraform_data.wait_for,
    null_resource.wait_for_csv,
    kubernetes_config_map_v1.mq_mqsc,
    kubernetes_config_map_v1.mq_ini,
    kubernetes_config_map_v1.mq_webuser,
    kubernetes_secret_v1.mq_tls,
    terraform_data.e2e_wait_for,
  ]

  lifecycle {
    precondition {
      condition     = !each.value.e2e_monitoring || local.e2em_endpoint != ""
      error_message = "QueueManager ${each.key} has e2e_monitoring, but there is no OTel collector endpoint: Monitoring ${var.e2e_monitoring_namespace}/${var.e2e_monitoring_instance} has no grpcs endpoint in its status. Install ../e2e-monitoring first, or set e2e_otel_endpoint."
    }
    precondition {
      condition     = !each.value.e2e_monitoring || local.e2em_token_sha != ""
      error_message = "QueueManager ${each.key} has e2e_monitoring, but Secret ${var.namespace}/${var.e2e_token_secret} (the e2em trace-client token) is missing or empty. Add \"${var.namespace}\" to ../e2e-monitoring trace_clients and apply it first."
    }
    precondition {
      condition     = !each.value.e2e_monitoring || try(data.external.e2em[0].result.ca_present, "") == "yes"
      error_message = "QueueManager ${each.key} has e2e_monitoring, but ConfigMap ${var.namespace}/${var.e2e_ca_configmap} has no service-ca.crt. Add \"${var.namespace}\" to ../e2e-monitoring trace_clients (create_ca_configmap = true) and apply it first."
    }
  }

  yaml_body = <<-YAML
    apiVersion: mq.ibm.com/v1beta1
    kind: QueueManager
    metadata:
      name: ${each.key}
      namespace: ${var.namespace}
    spec:
      license:
        accept: true
        license: ${each.value.license}
        use: ${each.value.license_use}
      version: ${each.value.mq_version}
%{if each.value.e2e_monitoring~}
      # Restart the pods when the e2em token changes (env is read at start).
      # telemetry: instana enabled with no agentHost (the docs' agentHost: ""),
      # which the operator stores as absent; spans go to OTLP_EXPORTER_*.
      annotations:
        ibm-integration-tf/e2em-token-sha: "${local.e2em_token_sha}"
      telemetry:
        tracing:
          instana:
            enabled: true
%{endif~}
      web:
        enabled: true
%{if var.web_console_auth == "integration-keycloak"~}
        console:
          authentication:
            provider: integration-keycloak
          authorization:
            provider: integration-keycloak
%{else~}
        manualConfig:
          configMap:
            name: ${kubernetes_config_map_v1.mq_webuser[each.key].metadata[0].name}
%{endif~}
      queueManager:
        name: ${each.value.qm_name}
%{if each.value.e2e_monitoring~}
        env:
          - name: SPAN_FORMAT
            value: otel
          - name: MONITOR_LEVEL
            value: ${var.e2e_monitor_level}
          - name: IBMMQ_RFH2_HEADERS_TO_EXPOSE
            value: "tId,cmp,messaging.ibmmq.qmgr.host"
          - name: OTLP_EXPORTER_GRPC_ENDPOINT
            value: "${local.e2em_endpoint}"
          - name: OTEL_RESOURCE_ATTRIBUTES
            value: "tId=cloudpak,cmp=IBM MQ,messaging.ibmmq.qmgr.host=${each.value.qm_name}"
          - name: E2EM_TOKEN
            valueFrom:
              secretKeyRef:
                name: ${var.e2e_token_secret}
                key: token
          - name: OTEL_EXPORTER_OTLP_HEADERS
            value: "authorization=Bearer $(E2EM_TOKEN)"
          - name: OTLP_EXPORTER_SSL_CACERT_PATH
            value: /var/run/secrets/e2em/service-ca.crt
%{if length(var.e2e_dest_monitor_level_off) > 0~}
          - name: IBMMQ_DEST_MONITOR_LEVEL_OFF
            value: "${join(",", var.e2e_dest_monitor_level_off)}"
%{endif~}
        files:
          - configMap:
              name: ${var.e2e_ca_configmap}
              defaultMountPath: /var/run/secrets/e2em
              items:
                - item: service-ca.crt
%{endif~}
        mqsc:
          - configMap:
              name: ${kubernetes_config_map_v1.mq_mqsc[each.key].metadata[0].name}
              items:
                - config.mqsc
        ini:
          - configMap:
              name: ${kubernetes_config_map_v1.mq_ini[each.key].metadata[0].name}
              items:
                - qm.ini
        storage:
          queueManager:
            type: ${each.value.storage_type}
            size: ${each.value.storage_size}
            storageClassName: ${each.value.storage_class}
        availability:
          type: ${each.value.availability_type}
%{if each.value.availability_type == "NativeHA"~}
          tls:
            secretName: ${kubernetes_secret_v1.mq_tls[each.key].metadata[0].name}
%{endif~}
      pki:
        keys:
          - name: default
            secret:
              secretName: ${kubernetes_secret_v1.mq_tls[each.key].metadata[0].name}
              items:
                - tls.key
                - tls.crt
        trust:
          - name: ca
            secret:
              secretName: ${kubernetes_secret_v1.mq_tls[each.key].metadata[0].name}
              items:
                - ca.crt
%{if var.mq_agent != null~}
          - name: mqagent
            secret:
              secretName: ${var.mq_agent.trust_secret}
              items:
                - mq-agent-ca.crt
                - mq-agent.crt
%{endif~}
  YAML
}

# Ready = the operator reports the QueueManager Running for its current spec
# (observedGeneration caught up), on 3 consecutive checks.
resource "null_resource" "wait_for_queue_manager" {
  for_each   = local.qm
  depends_on = [terraform_data.wait_for, kubectl_manifest.queue_manager]

  triggers = {
    spec = sha256(kubectl_manifest.queue_manager[each.key].yaml_body)
  }

  provisioner "local-exec" {
    command     = <<-EOT
      set -u
      R=queuemanagers.mq.ibm.com/${each.key}
      OK=0
      echo "Waiting for QueueManager ${each.key} (${each.value.availability_type}) to be Running..."
      for i in $(seq 1 ${var.queue_manager_wait_retries}); do
        J=$(kubectl get "$R" -n ${var.namespace} -o jsonpath='{.metadata.generation}|{.status.observedGeneration}|{.status.phase}' 2>/dev/null || true)
        IFS='|' read -r GEN OBS PHASE <<<"$J"
        # Older operators don't report observedGeneration: accept an empty one.
        if [ "$PHASE" = "Running" ] && { [ -z "$OBS" ] || [ "$GEN" = "$OBS" ]; }; then OK=$((OK+1)); else OK=0; fi
        echo "Attempt $i: phase=$${PHASE:-<none>} gen=$${GEN:-?}/observed=$${OBS:-?} healthy=$OK/3"
        if [ "$OK" -ge 3 ]; then
          echo "QueueManager ${each.key} is running."
          exit 0
        fi
        sleep 15
      done
      echo "Timed out waiting for QueueManager ${each.key}. Check: kubectl describe $R -n ${var.namespace}"
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
  }
}

##############################################################################
# 8. SNI Routes — one passthrough Route per SVRCONN channel per queue manager
#
# IBM MQ uses SNI to route incoming TLS connections to the correct channel.
# Hostname: digits unchanged, uppercase -> lowercase, '.' -> '2e-', '_' -> '5f-',
# then '.chl.mq.ibm.com'. It names only the channel, so a channel name must be
# unique across the queue managers of a cluster (checked below).
##############################################################################

locals {
  sni_routes = merge([
    for qm, q in local.qm : {
      for ch in q.sni_channels : "${qm}/${ch}" => {
        qm              = qm
        channel         = ch
        resource_suffix = lower(replace(replace(ch, ".", "-"), "_", "-"))
        sni_hostname    = "${lower(replace(replace(ch, ".", "2e-"), "_", "5f-"))}.chl.mq.ibm.com"
      }
    }
  ]...)
  sni_duplicate_hosts = [
    for h in distinct([for r in local.sni_routes : r.sni_hostname]) : h
    if length([for r in local.sni_routes : r if r.sni_hostname == h]) > 1
  ]
}

resource "kubectl_manifest" "sni_route" {
  depends_on = [terraform_data.wait_for, null_resource.wait_for_queue_manager]

  for_each = local.sni_routes

  yaml_body = <<-YAML
    apiVersion: route.openshift.io/v1
    kind: Route
    metadata:
      name: ${each.value.qm}-${each.value.resource_suffix}
      namespace: ${var.namespace}
      labels:
        app.kubernetes.io/instance: ${each.value.qm}
        app.kubernetes.io/component: sni-route
    spec:
      host: ${each.value.sni_hostname}
      to:
        kind: Service
        name: ${each.value.qm}-ibm-mq
      port:
        targetPort: 1414
      tls:
        termination: passthrough
  YAML

  lifecycle {
    precondition {
      condition     = length(local.sni_duplicate_hosts) == 0
      error_message = "Two queue managers define the same SVRCONN channel, so their SNI Routes would share a host (${join(", ", local.sni_duplicate_hosts)}). Give them different channel names (channel_name, or a different flavor), or limit the Routes with sni_channels."
    }
  }
}

##############################################################################
# State moves from the single-queue-manager version of this module
# (its queue manager was qm1 by default). Another name: tofu state mv.
##############################################################################

moved {
  from = kubernetes_config_map_v1.mq_mqsc
  to   = kubernetes_config_map_v1.mq_mqsc["qm1"]
}
moved {
  from = kubernetes_config_map_v1.mq_ini
  to   = kubernetes_config_map_v1.mq_ini["qm1"]
}
moved {
  from = kubernetes_config_map_v1.mq_webuser
  to   = kubernetes_config_map_v1.mq_webuser["qm1"]
}
moved {
  from = tls_private_key.qmgr
  to   = tls_private_key.qmgr["qm1"]
}
moved {
  from = tls_cert_request.qmgr
  to   = tls_cert_request.qmgr["qm1"]
}
moved {
  from = tls_locally_signed_cert.qmgr
  to   = tls_locally_signed_cert.qmgr["qm1"]
}
moved {
  from = kubernetes_secret_v1.mq_tls
  to   = kubernetes_secret_v1.mq_tls["qm1"]
}
moved {
  from = kubectl_manifest.queue_manager
  to   = kubectl_manifest.queue_manager["qm1"]
}
moved {
  from = null_resource.wait_for_queue_manager
  to   = null_resource.wait_for_queue_manager["qm1"]
}
moved {
  from = kubectl_manifest.sni_route["DEV.APP.SVRCONN"]
  to   = kubectl_manifest.sni_route["qm1/DEV.APP.SVRCONN"]
}
moved {
  from = kubectl_manifest.sni_route["MCP.SVRCONN"]
  to   = kubectl_manifest.sni_route["qm1/MCP.SVRCONN"]
}

##############################################################################
# Ordering hook for the root module (../main.tf): every resource here waits
# for var.wait_for (outputs of the modules installed before this one).
# Unused (null) when this folder is applied on its own.
##############################################################################

resource "terraform_data" "wait_for" {
  input = var.wait_for
}
