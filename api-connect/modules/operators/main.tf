##############################################################################
# modules/operators: shared prerequisites for every API Connect component
#
#   0. Check           cert-manager present? which operators already run?
#   1. CatalogSources  ibm-apiconnect, ibm-datapower-operator, opencloud-operators
#   2. Namespace       + ibm-entitlement-key pull secret + OperatorGroup
#   3. Subscriptions   ibm-apiconnect, datapower-operator, ibm-common-service-operator
#   4. Wait            every required operator is running (new or existing)
#
# Each operator is installed only if no deployment of it exists anywhere on the
# cluster (OLM or not). Objects are labelled ibm-integration-tf/owner=<owner>,
# so only the component module that created something keeps managing it; the
# others reuse it and never modify or delete it.
#
# Follows "Installing API Connect in a single namespace on OpenShift" (12.1.1):
# https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=software-installing-api-connect-in-single-namespace-openshift
##############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~> 1.14"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
  }
}

locals {
  kubeconfig  = pathexpand(var.kubeconfig_path)
  s           = var.settings
  owner_key   = "ibm-integration-tf/owner"
  owner_label = { (local.owner_key) = var.owner }

  # package => how it is installed and which Deployment proves it's running
  operators = {
    apic = {
      enabled    = true
      package    = "ibm-apiconnect"
      deployment = "ibm-apiconnect"
      channel    = local.s.apic_channel
      url        = local.s.apic_catalog_url
    }
    datapower = {
      enabled    = local.s.install_datapower
      package    = "datapower-operator"
      deployment = "datapower-operator"
      channel    = local.s.datapower_channel
      url        = local.s.datapower_catalog_url
    }
    common_services = {
      enabled    = local.s.install_common_services
      package    = "ibm-common-service-operator"
      deployment = "ibm-common-service-operator"
      channel    = local.s.common_services_channel
      url        = local.s.common_services_catalog_url
    }
  }
  required = { for k, o in local.operators : k => o if o.enabled }
}

##############################################################################
# 0. Check what already exists (one kubectl call at plan time)
##############################################################################

data "external" "existing" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    NS="${var.namespace}"
    SEL="${local.owner_key}=${var.owner}"
    dep() { kubectl get deployments -A --field-selector "metadata.name=$1" \
              -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {end}' 2>/dev/null | xargs; }
    # Common Services is namespace-scoped for APIC: only a copy in NS counts.
    nsdep() { kubectl get deployment "$1" -n "$NS" -o jsonpath='{.metadata.namespace}/{.metadata.name}' 2>/dev/null; }
    OWNED_SUBS=$(kubectl get subscriptions.operators.coreos.com -n "$NS" -l "$SEL" \
      -o jsonpath='{.items[*].spec.name}' 2>/dev/null | tr ' ' ',')
    NS_EXISTS=$(kubectl get namespace "$NS" -o name 2>/dev/null)
    NS_OWNER=$(kubectl get namespace "$NS" -o jsonpath='{.metadata.labels.ibm-integration-tf/owner}' 2>/dev/null)
    SECRET=$(kubectl get secret ibm-entitlement-key -n "$NS" -o name 2>/dev/null)
    SECRET_OWNER=$(kubectl get secret ibm-entitlement-key -n "$NS" -o jsonpath='{.metadata.labels.ibm-integration-tf/owner}' 2>/dev/null)
    OG_COUNT=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" -o name 2>/dev/null | wc -l | xargs)
    OG_OWNED=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" -l "$SEL" -o name 2>/dev/null | head -n1)
    CERTMGR=$(kubectl get crd certificates.cert-manager.io -o name 2>/dev/null)
    # CatalogSources that exist but belong to someone else (e.g. opencloud-operators
    # from cp-foundational-services): reused, never applied or deleted by this module.
    FOREIGN_CS=$(kubectl get catalogsources.operators.coreos.com -A \
      -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}={.metadata.labels.ibm-integration-tf/owner}{"\n"}{end}' 2>/dev/null \
      | awk -F= -v o="${var.owner}" '$2 != o {print $1}' | paste -sd, -)
    printf '{"apic":"%s","datapower":"%s","common_services":"%s","owned_subs":"%s","ns_exists":"%s","ns_owner":"%s","secret":"%s","secret_owner":"%s","og_count":"%s","og_owned":"%s","certmanager":"%s","foreign_cs":"%s"}' \
      "$(dep ibm-apiconnect)" "$(dep datapower-operator)" "$(nsdep ibm-common-service-operator)" \
      "$OWNED_SUBS" "$NS_EXISTS" "$NS_OWNER" "$SECRET" "$SECRET_OWNER" "$OG_COUNT" "$OG_OWNED" "$CERTMGR" "$FOREIGN_CS"
  EOT
  ]
}

locals {
  e          = data.external.existing.result
  owned_subs = compact(split(",", local.e.owned_subs))

  install = {
    for k, o in local.required : k => (
      local.s.install == "always" ? true :
      local.s.install == "never" ? false :
      local.e[k] == "" || contains(local.owned_subs, o.package)
    )
  }
  to_install  = { for k, o in local.required : k => o if local.install[k] }
  any_install = length(local.to_install) > 0

  manage_ns     = var.create_namespace && (local.e.ns_exists == "" || local.e.ns_owner == var.owner)
  manage_secret = local.e.secret == "" || local.e.secret_owner == var.owner
  manage_og     = local.any_install && local.s.create_operator_group && (local.e.og_count == "0" || local.e.og_owned != "")
}

resource "terraform_data" "preflight" {
  depends_on = [terraform_data.wait_for]
  lifecycle {
    precondition {
      condition     = !var.settings.require_cert_manager || local.e.certmanager != ""
      error_message = "cert-manager is not installed (no certificates.cert-manager.io CRD). Install \"cert-manager Operator for Red Hat OpenShift\" (channel stable-v1) from OperatorHub first."
    }
    precondition {
      condition     = !local.manage_secret || length(trimspace(var.entitlement_key)) > 0
      error_message = "ibm-entitlement-key does not exist in ${var.namespace}, so entitlement_key is required. Set it with: export TF_VAR_entitlement_key=<key>"
    }
  }
}

##############################################################################
# 1. CatalogSources: fetched from the IBM CASE repo and applied
##############################################################################

data "http" "catalog" {
  for_each = local.to_install
  url      = each.value.url

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Failed to fetch ${each.value.url} (HTTP ${self.status_code}). Check the CASE version in the URL."
    }
  }
}

data "kubectl_file_documents" "catalog" {
  for_each = local.to_install
  content  = data.http.catalog[each.key].response_body
}

locals {
  catalog_docs = merge([
    for k, d in data.kubectl_file_documents.catalog : {
      for path, doc in d.manifests : "${k}:${path}" => yamldecode(doc)
    }
  ]...)

  catalog_name = {
    for k in keys(local.to_install) : k => one([
      for key, doc in local.catalog_docs : doc.metadata.name
      if startswith(key, "${k}:") && doc.kind == "CatalogSource"
    ])
  }
}

resource "kubectl_manifest" "catalog_source" {
  for_each = {
    for k, doc in local.catalog_docs : k => doc
    if !(doc.kind == "CatalogSource" && contains(
      compact(split(",", local.e.foreign_cs)),
      "${try(doc.metadata.namespace, "openshift-marketplace")}/${doc.metadata.name}"
    ))
  }
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

  yaml_body = yamlencode(merge(each.value, {
    metadata = merge(each.value.metadata, {
      labels = merge(try(each.value.metadata.labels, {}), local.owner_label)
    })
  }))
}

resource "null_resource" "wait_for_catalog" {
  for_each   = local.to_install
  depends_on = [terraform_data.wait_for, kubectl_manifest.catalog_source]

  triggers = {
    catalog = sha256(data.http.catalog[each.key].response_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      CS=${local.catalog_name[each.key]}
      echo "Waiting for CatalogSource $CS to become READY..."
      for i in $(seq 1 ${local.s.catalog_wait_retries}); do
        STATUS=$(kubectl get catalogsources.operators.coreos.com "$CS" -n openshift-marketplace \
          -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null || true)
        echo "Attempt $i: $CS state = $${STATUS:-<none>}"
        [ "$STATUS" = "READY" ] && exit 0
        sleep 15
      done
      echo "Timed out waiting for CatalogSource $CS."
      exit 1
    EOT
  }
}

##############################################################################
# 2. Namespace, pull secret, OperatorGroup
##############################################################################

resource "kubectl_manifest" "namespace" {
  count      = local.manage_ns ? 1 : 0
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name   = var.namespace
      labels = local.owner_label
    }
  })

  wait = true
}

resource "kubectl_manifest" "ibm_entitlement_key" {
  count      = local.manage_secret ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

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

# Single-namespace install: the operators only watch this namespace.
resource "kubectl_manifest" "operatorgroup" {
  count      = local.manage_og ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1"
    kind       = "OperatorGroup"
    metadata = {
      name      = "${var.namespace}-og"
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = {
      targetNamespaces = [var.namespace]
    }
  })
}

##############################################################################
# 3. Subscriptions
##############################################################################

resource "kubectl_manifest" "subscription" {
  for_each = local.to_install
  depends_on = [
    terraform_data.wait_for,
    kubectl_manifest.namespace,
    kubectl_manifest.operatorgroup,
    null_resource.wait_for_catalog,
  ]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1alpha1"
    kind       = "Subscription"
    metadata = {
      name      = each.value.package
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = {
      channel             = each.value.channel
      installPlanApproval = local.s.install_plan_approval
      name                = each.value.package
      source              = local.catalog_name[each.key]
      sourceNamespace     = "openshift-marketplace"
    }
  })
}

##############################################################################
# 4. Wait until every required operator is running
#    Installed here:  the Subscription's installedCSV reaches Succeeded.
#    Already there:   its Deployment (in any namespace) has an available pod.
##############################################################################

resource "null_resource" "wait_for_operators" {
  for_each   = local.required
  depends_on = [terraform_data.wait_for, kubectl_manifest.subscription]

  triggers = {
    mode         = local.install[each.key] ? "install" : "existing"
    subscription = try(kubectl_manifest.subscription[each.key].yaml_body, "")
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
      MODE       = local.install[each.key] ? "install" : "existing"
      PKG        = each.value.package
      DEPLOY     = each.value.deployment
    }
    command = <<-EOT
      set -u
      if [ "$MODE" = "existing" ]; then
        echo "$PKG already installed (${local.e[each.key]}), skipping its install."
      fi
      for i in $(seq 1 ${local.s.csv_wait_retries}); do
        if [ "$MODE" = "install" ]; then
          CSV=$(kubectl get subscriptions.operators.coreos.com "$PKG" -n "$NS" -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
          STATE=""
          [ -n "$CSV" ] && STATE=$(kubectl get clusterserviceversions.operators.coreos.com "$CSV" -n "$NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
          echo "Attempt $i: $PKG CSV = $${CSV:-<pending>}, phase = $${STATE:-<none>}"
          [ "$STATE" = "Succeeded" ] && exit 0
        else
          AVAIL=$(kubectl get deployments -A --field-selector "metadata.name=$DEPLOY" \
            -o jsonpath='{.items[0].status.availableReplicas}' 2>/dev/null || true)
          echo "Attempt $i: $DEPLOY available replicas = $${AVAIL:-0}"
          [ "$${AVAIL:-0}" -ge 1 ] 2>/dev/null && exit 0
        fi
        sleep 30
      done
      echo "Timed out waiting for $PKG. Check: kubectl get sub,installplan,csv -n $NS"
      exit 1
    EOT
  }
}

##############################################################################
# Ordering hook for the root module (../main.tf): every resource here waits
# for var.wait_for (outputs of the modules installed before this one).
# Unused (null) when this folder is applied on its own.
##############################################################################

resource "terraform_data" "wait_for" {
  input = var.wait_for
}
