##############################################################################
# datapower: IBM DataPower Gateway for IBM Integration Software 16.2.1
#
#   0. Checks          Does a datapower-operator already watch the namespace?
#                      Any other DataPower operator that a cluster-scoped
#                      install would clash with?
#   1-3. Operator      CatalogSource + Namespace/secret/OperatorGroup +
#                      Subscription. SKIPPED when an operator already watches
#                      the namespace (for example API Connect's, in apic).
#   4. Gateway         admin Secret, one ConfigMap per domain (config_dir),
#                      DataPowerService; wait for Ready
#   5. Access          Service (the operator creates only a headless one) and
#                      a Route per exposed port (webgui, rest-mgmt, ...)
#
# CASE ibm-datapower-operator 1.18.8 = operator 1.18.8 (channel v1.18-sc2),
# firmware 11.0-sc2, license L-MBWD-G64ATA (the operator's alm-examples).
##############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~> 1.14"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.20.0, < 4.0.0"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
  }
}

locals {
  kubeconfig = pathexpand(var.kubeconfig_path)

  op_ns          = coalesce(var.operator_namespace, var.namespace)
  cluster_scoped = local.op_ns != var.namespace

  owner       = "datapower"
  owner_label = { "ibm-integration-tf/owner" = local.owner }
  package     = "datapower-operator"

  catalog_manifests = local.install_operator ? data.kubectl_file_documents.catalog_sources[0].manifests : {}

  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([
      for doc in values(local.catalog_manifests) : yamldecode(doc).metadata.name
      if yamldecode(doc).kind == "CatalogSource"
    ]), null),
    "ibm-datapower-operator-catalog"
  )

  # CASE 1.18.8 = CSV datapower-operator.v1.18.8.
  case_version = try(regex("/ibm-datapower-operator/([0-9]+\\.[0-9]+\\.[0-9]+)/", var.catalog_sources_url)[0], "")
  expected_csv = local.case_version != "" ? "${local.package}.v${local.case_version}" : ""
}

##############################################################################
# 0. Checks
##############################################################################

data "external" "existing" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    NS="${var.namespace}"
    LABEL="ibm-integration-tf/owner=${local.owner}"
    # An operator watches NS when its CSV is in NS: its own (OwnNamespace) or
    # the copy OLM puts in every namespace for a cluster-scoped one.
    WATCH=$(for n in "$NS" openshift-operators; do
        kubectl get clusterserviceversions.operators.coreos.com -n "$n" -o name 2>/dev/null
      done | sed 's|.*/||' | grep '^${local.package}\.' | sort -u | paste -sd, - || true)
    # Real (not copied) DataPower operators elsewhere, as ns/csv.
    OTHERS=$(kubectl get clusterserviceversions.operators.coreos.com -A --no-headers \
        -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,REASON:.status.reason 2>/dev/null \
      | awk -v ns="$NS" '$2 ~ /^${local.package}\./ && $3 != "Copied" && $1 != ns && $1 != "openshift-operators" {print $1"/"$2}' \
      | paste -sd, - || true)
    SUB=$(kubectl get subscriptions.operators.coreos.com -n "${local.op_ns}" -o name 2>/dev/null \
      | sed 's|.*/||' | grep -x '${local.package}' | head -n1 || true)
    OWNED_SUB=$(kubectl get subscriptions.operators.coreos.com -n "${local.op_ns}" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    OTHER_NS="${local.cluster_scoped ? var.namespace : "openshift-operators"}"
    OWNED_SUB_OTHER=$(kubectl get subscriptions.operators.coreos.com -n "$OTHER_NS" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    NSX=$(kubectl get namespace "$NS" -o name 2>/dev/null || true)
    OWNED_NS=$(kubectl get namespace --field-selector metadata.name="$NS" -l "$LABEL" -o name 2>/dev/null || true)
    OG_COUNT=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    OWNED_OG=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    SECRET=$(kubectl get secret ibm-entitlement-key -n "$NS" -o name 2>/dev/null || true)
    OWNED_SECRET=$(kubectl get secret --field-selector metadata.name=ibm-entitlement-key -n "$NS" -l "$LABEL" -o name 2>/dev/null || true)
    printf '{"watch":"%s","others":"%s","sub":"%s","owned_sub":"%s","owned_sub_other":"%s","ns":"%s","owned_ns":"%s","og_count":"%s","owned_og":"%s","secret":"%s","owned_secret":"%s"}' \
      "$WATCH" "$OTHERS" "$SUB" "$OWNED_SUB" "$OWNED_SUB_OTHER" "$NSX" "$OWNED_NS" "$OG_COUNT" "$OWNED_OG" "$SECRET" "$OWNED_SECRET"
  EOT
  ]
}

locals {
  existing       = data.external.existing.result
  watching_csvs  = compact(split(",", local.existing.watch))
  other_csvs     = compact(split(",", local.existing.others))
  operator_owned = local.existing.owned_sub != ""

  # Skip the operator when one already watches the namespace (unless it's ours).
  install_operator = (
    var.operator_install == "always" ? true :
    var.operator_install == "never" ? false :
    length(local.watching_csvs) == 0 || local.operator_owned
  )

  manage_namespace = local.install_operator && var.create_namespace && (local.existing.ns == "" || local.existing.owned_ns != "")
  manage_og        = !local.cluster_scoped && local.install_operator && var.create_operator_group && (local.existing.og_count == "0" || local.existing.owned_og != "")
  manage_secret    = var.create_pull_secret && (local.existing.secret == "" || local.existing.owned_secret != "")
}

resource "terraform_data" "preflight" {
  depends_on = [terraform_data.wait_for]
  input      = local.install_operator

  lifecycle {
    precondition {
      condition     = local.existing.owned_sub_other == ""
      error_message = "This module installed the operator ${local.cluster_scoped ? "namespace-scoped in ${var.namespace}" : "cluster-scoped in openshift-operators"}, and operator_namespace now says otherwise. Run tofu destroy first, then apply with the new scope."
    }
    precondition {
      condition     = !(local.install_operator && local.cluster_scoped && length(local.other_csvs) > 0)
      error_message = "A namespace-scoped DataPower operator already exists (${join(", ", local.other_csvs)}), so a cluster-scoped one would conflict in OLM. Set operator_namespace = null (namespace-scoped in ${var.namespace}), or put the gateway in a namespace that operator watches (namespace = \"${try(split("/", local.other_csvs[0])[0], "")}\")."
    }
    precondition {
      condition     = !local.install_operator || local.existing.sub == "" || local.operator_owned
      error_message = "Subscription ${local.package} already exists in ${local.op_ns} and wasn't created by this module. Use operator_install = \"auto\" or \"never\" to reuse it."
    }
    precondition {
      condition     = !local.manage_secret || local.existing.secret != "" || length(trimspace(var.entitlement_key)) > 0
      error_message = "ibm-entitlement-key doesn't exist in ${var.namespace}, so entitlement_key is required. Set it with: export TF_VAR_entitlement_key=<key>"
    }
    precondition {
      condition     = local.install_operator || local.existing.ns != "" || var.operator_install == "never"
      error_message = "Namespace ${var.namespace} doesn't exist and no operator is being installed into it."
    }
  }
}

##############################################################################
# 1. CatalogSource: fetched from the IBM CASE repo and applied
##############################################################################

data "http" "catalog_sources" {
  count = local.install_operator ? 1 : 0
  url   = var.catalog_sources_url

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Failed to fetch ${var.catalog_sources_url} (HTTP ${self.status_code}). Check the CASE version in the URL."
    }
  }
}

data "kubectl_file_documents" "catalog_sources" {
  count   = local.install_operator ? 1 : 0
  content = data.http.catalog_sources[0].response_body
}

# The CatalogSource is shared (API Connect applies the same one), so it's
# applied without an owner label and kept on destroy.
resource "kubectl_manifest" "catalog_source" {
  for_each   = local.catalog_manifests
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

  apply_only = true
  yaml_body  = each.value
}

resource "null_resource" "wait_for_catalog" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.catalog_source]

  triggers = {
    catalog = sha256(data.http.catalog_sources[0].response_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      echo "Waiting for CatalogSource ${local.catalog_source_name} to become READY..."
      sleep 5
      for i in $(seq 1 ${var.catalog_wait_retries}); do
        STATUS=$(kubectl get catalogsources.operators.coreos.com ${local.catalog_source_name} \
          -n openshift-marketplace -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null || true)
        echo "Attempt $i: CatalogSource state = $${STATUS:-<none>}"
        [ "$STATUS" = "READY" ] && { echo "CatalogSource is ready."; exit 0; }
        sleep 15
      done
      echo "Timed out waiting for CatalogSource ${local.catalog_source_name}."
      exit 1
    EOT
  }
}

##############################################################################
# 2. Namespace, IBM Entitlement Key, OperatorGroup
##############################################################################

resource "kubernetes_namespace_v1" "dp" {
  count      = local.manage_namespace ? 1 : 0
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

  metadata {
    name = var.namespace
    labels = merge(local.owner_label, {
      "kubernetes.io/metadata.name" = var.namespace
    })
  }

  lifecycle {
    ignore_changes = [metadata[0].annotations, metadata[0].labels]
  }
}

resource "kubectl_manifest" "ibm_entitlement_key" {
  count      = local.manage_secret && length(trimspace(var.entitlement_key)) > 0 ? 1 : 0
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.dp, terraform_data.preflight]

  sensitive_fields = ["data"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "kubernetes.io/dockerconfigjson"
    metadata = {
      name      = "ibm-entitlement-key"
      namespace = var.namespace
      labels    = local.owner_label
    }
    data = {
      ".dockerconfigjson" = base64encode(jsonencode({
        auths = {
          "cp.icr.io" = {
            username = "cp"
            password = var.entitlement_key
            auth     = base64encode("cp:${var.entitlement_key}")
          }
        }
      }))
    }
  })
}

resource "kubectl_manifest" "operatorgroup" {
  count      = local.manage_og ? 1 : 0
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.dp]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1"
    kind       = "OperatorGroup"
    metadata = {
      name      = "datapower-operatorgroup"
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = {
      targetNamespaces = [var.namespace]
    }
  })
}

##############################################################################
# 3. Subscription: datapower-operator (skipped when one already watches)
##############################################################################

# Destroy-time cleanup: OLM leaves the CSV behind when a Subscription is
# deleted. CRDs are kept (other DataPower operators, e.g. API Connect's, use them).
resource "null_resource" "uninstall_cleanup" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for]

  triggers = {
    kubeconfig = local.kubeconfig
    namespace  = local.op_ns
    package    = local.package
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = self.triggers.kubeconfig
    }
    command = <<-EOT
      set -u
      kubectl delete clusterserviceversions.operators.coreos.com -n ${self.triggers.namespace} \
        -l operators.coreos.com/${self.triggers.package}.${self.triggers.namespace} --ignore-not-found || true
    EOT
  }
}

resource "kubectl_manifest" "subscription" {
  count = local.install_operator ? 1 : 0
  depends_on = [
    terraform_data.wait_for,
    kubernetes_namespace_v1.dp,
    kubectl_manifest.operatorgroup,
    null_resource.wait_for_catalog,
    null_resource.uninstall_cleanup,
  ]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1alpha1"
    kind       = "Subscription"
    metadata = {
      name      = local.package
      namespace = local.op_ns
      labels    = local.owner_label
    }
    spec = {
      channel             = var.channel
      installPlanApproval = var.install_plan_approval
      name                = local.package
      source              = local.catalog_source_name
      sourceNamespace     = "openshift-marketplace"
    }
  })
}

resource "null_resource" "wait_for_csv" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.subscription, terraform_data.preflight]

  triggers = {
    mode         = local.install_operator ? "install" : "existing"
    subscription = try(kubectl_manifest.subscription[0].yaml_body, "")
    expected_csv = local.install_operator ? local.expected_csv : ""
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG   = local.kubeconfig
      MODE         = local.install_operator ? "install" : "existing"
      NS           = var.namespace
      OP_NS        = local.op_ns
      EXPECTED_CSV = local.install_operator ? local.expected_csv : ""
      FOUND        = join(", ", local.watching_csvs)
    }
    command = <<-EOT
      set -u
      if [ "$MODE" = "existing" ]; then
        echo "DataPower operator already watches $NS ($${FOUND:-not yet}), skipping operator install."
      fi
      echo "Waiting for the DataPower operator CSV $${EXPECTED_CSV:-} to reach Succeeded..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        CSV=""
        CSV_NS=$OP_NS
        if [ "$MODE" = "install" ]; then
          CSV=$(kubectl get subscriptions.operators.coreos.com ${local.package} -n "$OP_NS" \
            -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
        else
          # The CSV in NS: the operator's own, or OLM's copy of a cluster-scoped one.
          CSV_NS=$NS
          CSV=$(kubectl get clusterserviceversions.operators.coreos.com -n "$NS" -o name 2>/dev/null \
            | sed 's|.*/||' | grep '^${local.package}\.' | head -n1 || true)
        fi
        PHASE=""
        if [ -n "$CSV" ]; then
          PHASE=$(kubectl get clusterserviceversions.operators.coreos.com "$CSV" -n "$CSV_NS" \
            -o jsonpath='{.status.phase}' 2>/dev/null || true)
        fi
        echo "Attempt $i: CSV = $${CSV:-<pending>}, phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Succeeded" ] && { [ -z "$EXPECTED_CSV" ] || [ "$CSV" = "$EXPECTED_CSV" ]; }; then
          echo "Operator CSV $CSV is ready."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out waiting for the operator CSV. Check: kubectl get sub,installplan,csv -n $OP_NS"
      exit 1
    EOT
  }
}

##############################################################################
# 4. DataPowerService: admin secret, domain ConfigMaps, the CR
##############################################################################

resource "random_password" "admin" {
  count = var.admin_password == null ? 1 : 0

  length           = 20
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  special          = true
  override_special = "-_."
}

locals {
  admin_password = coalesce(var.admin_password, try(random_password.admin[0].result, null))
  admin_secret   = "${var.instance_name}-admin-credentials"

  # config_dir: top-level *.cfg = default domain; <domain>/*.cfg = that domain.
  config_dir   = var.config_dir == null ? "${path.module}/config" : var.config_dir
  config_files = local.config_dir == "" ? [] : sort(fileset(local.config_dir, "{*.cfg,*/*.cfg}"))
  domain_files = {
    for f in local.config_files : (dirname(f) == "." ? "default" : dirname(f)) => f...
  }
  domain_data = {
    for d, files in local.domain_files : d => { for f in files : basename(f) => file("${local.config_dir}/${f}") }
  }
  # The content hash in the name changes the DataPowerService spec when the
  # configuration changes, so the operator rolls the pods out to load it.
  domain_cm = {
    for d, data in local.domain_data : d => "${var.instance_name}-${d}-cfg-${substr(sha256(jsonencode(data)), 0, 8)}"
  }

  service_spec = merge({
    license = {
      accept  = var.license_accept
      license = var.license
      use     = var.license_use
    }
    version   = var.version_channel
    replicas  = var.replicas
    resources = var.resources
    users = [{
      name           = "admin"
      accessLevel    = "privileged"
      passwordSecret = local.admin_secret
    }]
    }, length(local.domain_cm) == 0 ? {} : {
    domains = [for d in sort(keys(local.domain_cm)) : {
      name  = d
      dpApp = { config = [local.domain_cm[d]] }
    }]
  }, var.service_overrides)
}

resource "kubectl_manifest" "admin_secret" {
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.dp, terraform_data.preflight]

  sensitive_fields = ["data"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "Opaque"
    metadata = {
      name      = local.admin_secret
      namespace = var.namespace
      labels    = local.owner_label
    }
    data = {
      password = base64encode(local.admin_password)
    }
  })
}

resource "kubernetes_config_map_v1" "domain" {
  for_each   = local.domain_data
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.dp, terraform_data.preflight]

  metadata {
    name      = local.domain_cm[each.key]
    namespace = var.namespace
    labels    = local.owner_label
  }

  # Default domain: auto-startup.cfg; application domains: <domain>.cfg.
  data = each.value

  # New name on change: create it before the CR points to it, delete the old after.
  lifecycle {
    create_before_destroy = true
  }
}

resource "kubectl_manifest" "datapower" {
  depends_on = [
    terraform_data.wait_for,
    null_resource.wait_for_csv,
    kubectl_manifest.ibm_entitlement_key,
    kubectl_manifest.admin_secret,
    kubernetes_config_map_v1.domain,
  ]

  # On destroy, wait until the operator has removed its finalizer.
  wait = true

  yaml_body = yamlencode({
    apiVersion = "datapower.ibm.com/v1beta3"
    kind       = "DataPowerService"
    metadata = {
      name      = var.instance_name
      namespace = var.namespace
      labels = merge(local.owner_label, {
        "backup.datapower.ibm.com/component" = "datapowerservice"
      })
    }
    spec = local.service_spec
  })
}

# Waits for the operator's StatefulSet rollout (new spec or configuration),
# then for the Ready condition.
resource "null_resource" "wait_for_datapower" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.datapower]

  triggers = {
    uid  = kubectl_manifest.datapower.uid
    spec = sha256(kubectl_manifest.datapower.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
      NAME       = var.instance_name
      RETRIES    = var.wait_retries
    }
    command = <<-EOT
      set -u
      R="datapowerservices.datapower.ibm.com/$NAME"
      # Give the operator time to update the StatefulSet, so Ready isn't
      # still the old pods' status.
      sleep 20
      for i in $(seq 1 20); do
        kubectl get statefulset "$NAME" -n "$NS" -o name >/dev/null 2>&1 && break
        echo "Waiting for StatefulSet $NAME ($i/20)..."
        sleep 15
      done
      kubectl rollout status statefulset "$NAME" -n "$NS" --timeout=$((RETRIES * 30))s || true
      echo "Waiting for $R to be Ready..."
      for i in $(seq 1 "$RETRIES"); do
        READY=$(kubectl get "$R" -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
        MSG=$(kubectl get "$R" -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].message}' 2>/dev/null || true)
        echo "Attempt $i: Ready = $${READY:-<none>} $${MSG:+($MSG)}"
        [ "$READY" = "True" ] && { echo "$NAME is Ready."; exit 0; }
        sleep 30
      done
      echo "Timed out. Conditions:"
      kubectl get "$R" -n "$NS" -o jsonpath='{range .status.conditions[*]}{.type}={.status}: {.message}{"\n"}{end}' 2>/dev/null || true
      kubectl get pods -n "$NS" -l "app.kubernetes.io/instance=$NS-$NAME" 2>/dev/null || true
      exit 1
    EOT
  }
}

##############################################################################
# 5. Service + Routes
##############################################################################

resource "kubernetes_service_v1" "datapower" {
  count      = length(var.routes) > 0 ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.datapower]

  metadata {
    name      = var.instance_name
    namespace = var.namespace
    labels    = local.owner_label
  }

  spec {
    type = "ClusterIP"
    # The labels the operator puts on the DataPower pods.
    selector = {
      "app.kubernetes.io/instance" = "${var.namespace}-${var.instance_name}"
      "app.kubernetes.io/name"     = "datapower"
    }

    dynamic "port" {
      for_each = var.routes
      content {
        name        = port.key
        port        = port.value.port
        target_port = port.value.port
        protocol    = "TCP"
      }
    }
  }
}

resource "kubectl_manifest" "route" {
  for_each   = var.routes
  depends_on = [terraform_data.wait_for, kubernetes_service_v1.datapower]

  yaml_body = yamlencode({
    apiVersion = "route.openshift.io/v1"
    kind       = "Route"
    metadata = {
      name      = "${var.instance_name}-${each.key}"
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = merge({
      to   = { kind = "Service", name = var.instance_name, weight = 100 }
      port = { targetPort = each.key }
      }, each.value.termination == "none" ? {} : {
      tls = merge(
        { termination = each.value.termination },
        each.value.termination == "edge" ? { insecureEdgeTerminationPolicy = "Redirect" } : {}
      )
    })
  })
}

data "kubernetes_resource" "route" {
  for_each   = var.routes
  depends_on = [kubectl_manifest.route]

  api_version = "route.openshift.io/v1"
  kind        = "Route"

  metadata {
    name      = "${var.instance_name}-${each.key}"
    namespace = var.namespace
  }
}

##############################################################################
# Ordering hook for the root module (../main.tf). Unused (null) when this
# folder is applied on its own.
##############################################################################

resource "terraform_data" "wait_for" {
  input = var.wait_for
}
