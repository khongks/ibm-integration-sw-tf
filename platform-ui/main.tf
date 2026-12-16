##############################################################################
# platform-ui: IBM Cloud Pak for Integration Platform UI (PlatformNavigator)
#
#   0. Check           is a Platform UI operator already serving the namespace?
#   1-3. Operator      CatalogSource + Namespace/secret/OperatorGroup +
#                      Subscription (skipped if yes)
#   4. Platform UI     PlatformNavigator CR, wait for Ready
#   5. Endpoints       read the UI URL from the CR status
#
# Operator 9.0.x = CP4I 16.2.1. It deploys its own Keycloak (Red Hat build of
# Keycloak, from the same catalog) and PostgreSQL, so IBM Cloud Pak
# foundational services aren't needed. cert-manager is (../cert-manager).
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
  }
}

locals {
  # Expanded so the local-exec scripts use the same cluster as the providers.
  kubeconfig = pathexpand(var.kubeconfig_path)

  # Where the operator Subscription lives. Cluster-scoped when it isn't the
  # instance namespace (openshift-operators has the global OperatorGroup).
  op_ns          = coalesce(var.operator_namespace, var.namespace)
  cluster_scoped = local.op_ns != var.namespace

  # Keycloak and the initial admin credentials: in the operator namespace when
  # namespace-scoped, in ibm-common-services (the default) when cluster-scoped.
  keycloak_namespace = local.cluster_scoped ? "ibm-common-services" : var.namespace

  owner       = "platform-ui"
  owner_label = { "ibm-integration-tf/owner" = local.owner }
  package     = "ibm-integration-platform-navigator"

  catalog_manifests = local.install_operator ? data.kubectl_file_documents.catalog_sources[0].manifests : {}

  # Use the explicit override if set, otherwise take the CatalogSource name from the fetched YAML.
  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([
      for doc in values(local.catalog_manifests) : yamldecode(doc).metadata.name
      if yamldecode(doc).kind == "CatalogSource"
    ]), null),
    "ibm-integration-platform-navigator-catalog"
  )

  # The CASE version equals the operator version (CASE 9.0.2 = CSV v9.0.2).
  # Used to wait for the right CSV during an upgrade, not just any Succeeded one.
  case_version = try(regex("/${local.package}/([0-9]+\\.[0-9]+\\.[0-9]+)/", var.catalog_sources_url)[0], "")
  expected_csv = local.case_version != "" ? "${local.package}.v${local.case_version}" : ""
}

##############################################################################
# 0. Checks
#    An ibm-integration-platform-navigator CSV in the namespace (or a copied
#    one in openshift-operators) means the operator is already there, so
#    steps 1-3 are skipped. A Subscription carrying our owner label means this
#    module installed it, so it keeps managing it.
##############################################################################

data "external" "existing" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    NS="${var.namespace}"
    LABEL="ibm-integration-tf/owner=${local.owner}"
    CSVS=$(for n in "$NS" openshift-operators; do
        kubectl get clusterserviceversions.operators.coreos.com -n "$n" -o name 2>/dev/null
      done | sed 's|.*/||' | grep '^${local.package}\.' | sort -u | paste -sd, - || true)
    OWNED_SUB=$(kubectl get subscriptions.operators.coreos.com -n "${local.op_ns}" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    # Our Subscription in the other scope (instance namespace vs openshift-operators).
    OTHER_NS="${local.cluster_scoped ? var.namespace : "openshift-operators"}"
    OWNED_SUB_OTHER=$(kubectl get subscriptions.operators.coreos.com -n "$OTHER_NS" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    NSX=$(kubectl get namespace "$NS" -o name 2>/dev/null || true)
    OWNED_NS=$(kubectl get namespace --field-selector metadata.name="$NS" -l "$LABEL" -o name 2>/dev/null || true)
    OG_COUNT=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    OWNED_OG=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    SECRET=$(kubectl get secret ibm-entitlement-key -n "$NS" -o name 2>/dev/null || true)
    OWNED_SECRET=$(kubectl get secret --field-selector metadata.name=ibm-entitlement-key -n "$NS" -l "$LABEL" -o name 2>/dev/null || true)
    CM=$(kubectl get deployments -A --field-selector metadata.name=cert-manager-webhook --no-headers \
        -o custom-columns=NS:.metadata.namespace 2>/dev/null | head -n1 || true)
    printf '{"owned_sub_other":"%s","csvs":"%s","owned_sub":"%s","ns":"%s","owned_ns":"%s","og_count":"%s","owned_og":"%s","secret":"%s","owned_secret":"%s","cert_manager":"%s"}' \
      "$OWNED_SUB_OTHER" "$CSVS" "$OWNED_SUB" "$NSX" "$OWNED_NS" "$OG_COUNT" "$OWNED_OG" "$SECRET" "$OWNED_SECRET" "$CM"
  EOT
  ]
}

locals {
  existing       = data.external.existing.result
  existing_csvs  = compact(split(",", local.existing.csvs))
  operator_owned = local.existing.owned_sub != ""

  install_operator = (
    var.operator_install == "always" ? true :
    var.operator_install == "never" ? false :
    length(local.existing_csvs) == 0 || local.operator_owned
  )

  # Never adopt (and later delete) a namespace or OperatorGroup someone else
  # created. OLM allows only one OperatorGroup per namespace.
  manage_namespace = local.install_operator && var.create_namespace && (local.existing.ns == "" || local.existing.owned_ns != "")
  manage_og        = !local.cluster_scoped && local.install_operator && var.create_operator_group && (local.existing.og_count == "0" || local.existing.owned_og != "")

  # The pull secret is managed when installing the operator, or when it's
  # missing. An existing one from someone else is shared and left alone.
  manage_secret = local.existing.secret == "" || local.existing.owned_secret != "" || (local.install_operator && local.manage_namespace)
}

resource "terraform_data" "preflight" {
  depends_on = [terraform_data.wait_for]
  input      = local.install_operator

  lifecycle {
    precondition {
      condition     = local.existing.owned_sub_other == ""
      error_message = "This module installed the operator ${local.cluster_scoped ? "namespace-scoped in ${var.namespace}" : "cluster-scoped in openshift-operators"}, and operator_namespace now says otherwise. Changing the scope in place would remove the operator and namespace. Run tofu destroy first, then apply with the new scope."
    }
    precondition {
      condition     = !var.require_cert_manager || local.existing.cert_manager != ""
      error_message = "cert-manager isn't running on the cluster. Platform UI needs it: apply ../cert-manager first (or set require_cert_manager = false)."
    }
  }
}

# State written by the earlier version of this module.
moved {
  from = kubernetes_namespace_v1.integration
  to   = kubernetes_namespace_v1.integration[0]
}

moved {
  from = kubectl_manifest.operatorgroup
  to   = kubectl_manifest.operatorgroup[0]
}

moved {
  from = kubectl_manifest.subscription
  to   = kubectl_manifest.subscription[0]
}

moved {
  from = kubectl_manifest.add_catalog_source["0"]
  to   = kubectl_manifest.add_catalog_source["/apis/operators.coreos.com/v1alpha1/namespaces/openshift-marketplace/catalogsources/ibm-integration-platform-navigator-catalog"]
}

moved {
  from = null_resource.wait_for_catalog
  to   = null_resource.wait_for_catalog[0]
}

##############################################################################
# 1. CatalogSource: fetched from the IBM CASE repo and applied
#    Same as: kubectl apply -f <catalog_sources_url>
#    Changing the CASE version updates the catalog image in place, and OLM
#    then upgrades the operator (the 9.0.x CSV replaces anything >= 4.0.0).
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

resource "kubectl_manifest" "add_catalog_source" {
  depends_on = [terraform_data.wait_for]
  # Keyed by the resource's API path, so the keys stay stable if documents are reordered.
  for_each = local.catalog_manifests

  yaml_body = yamlencode(merge(yamldecode(each.value), {
    metadata = merge(yamldecode(each.value).metadata, { labels = local.owner_label })
  }))
}

resource "null_resource" "wait_for_catalog" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.add_catalog_source]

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
      # Give OLM a moment to roll the catalog pod after an image change.
      sleep 10
      for i in $(seq 1 ${var.catalog_wait_retries}); do
        STATUS=$(kubectl get catalogsources.operators.coreos.com ${local.catalog_source_name} \
          -n openshift-marketplace \
          -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null || true)
        echo "Attempt $i: CatalogSource state = $${STATUS:-<none>}"
        if [ "$STATUS" = "READY" ]; then
          echo "CatalogSource is ready."
          exit 0
        fi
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

resource "kubernetes_namespace_v1" "integration" {
  count      = local.manage_namespace ? 1 : 0
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

  metadata {
    name = var.namespace
    labels = merge(local.owner_label, {
      "kubernetes.io/metadata.name" = var.namespace
    })
  }

  # OLM and OpenShift add their own labels and annotations (the owner label
  # is set at create time).
  lifecycle {
    ignore_changes = [metadata[0].annotations, metadata[0].labels]
  }
}

# Image pull secret for cp.icr.io (Platform UI and Keycloak images).
resource "kubectl_manifest" "ibm_entitlement_key" {
  count      = local.manage_secret ? 1 : 0
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.integration]

  # Keep the pull secret contents out of plan output.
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

  lifecycle {
    precondition {
      condition     = length(trimspace(var.entitlement_key)) > 0
      error_message = "entitlement_key must not be empty (ibm-entitlement-key doesn't exist in ${var.namespace}). Set it with: export TF_VAR_entitlement_key=<key>"
    }
  }
}

resource "kubectl_manifest" "operatorgroup" {
  count      = local.manage_og ? 1 : 0
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.integration]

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
# 3. Subscription: ibm-integration-platform-navigator
##############################################################################

resource "kubectl_manifest" "subscription" {
  count = local.install_operator ? 1 : 0
  depends_on = [
    terraform_data.wait_for,
    kubernetes_namespace_v1.integration,
    kubectl_manifest.operatorgroup,
    null_resource.wait_for_catalog,
  ]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1alpha1"
    kind       = "Subscription"
    metadata = {
      name      = local.package
      namespace = local.op_ns
      labels = merge(local.owner_label, {
        "backup.integration.ibm.com/component" = "subscription"
      })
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

# Runs in both cases: after an install or upgrade it waits for the CSV of the
# CASE version in catalog_sources_url (so an old CSV that is still Succeeded
# during an upgrade doesn't count); when reusing an operator it checks that
# the existing CSV is Succeeded.
resource "null_resource" "wait_for_csv" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.subscription]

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
    }
    command = <<-EOT
      set -u
      if [ "$MODE" = "existing" ]; then
        echo "Platform UI operator already installed (${join(", ", local.existing_csvs)}), skipping operator install."
      fi
      echo "Waiting for the Platform UI operator CSV $${EXPECTED_CSV:-} to reach Succeeded..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        CSV=""
        CSV_NS=$OP_NS
        if [ "$MODE" = "install" ]; then
          CSV=$(kubectl get subscriptions.operators.coreos.com ${local.package} -n "$OP_NS" \
            -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
        else
          for CSV_NS in "$NS" openshift-operators; do
            CSV=$(kubectl get clusterserviceversions.operators.coreos.com -n "$CSV_NS" -o name 2>/dev/null \
              | sed 's|.*/||' | grep '^${local.package}\.' | head -n1 || true)
            [ -n "$CSV" ] && break
          done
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
      echo "Timed out waiting for the operator CSV. Check: kubectl get sub,installplan,csv -n $NS"
      exit 1
    EOT
  }
}

##############################################################################
# 4. PlatformNavigator CR: the Platform UI instance
##############################################################################

resource "kubectl_manifest" "platform_navigator" {
  depends_on = [
    terraform_data.wait_for,
    null_resource.wait_for_csv,
    kubectl_manifest.ibm_entitlement_key,
  ]

  # On destroy, wait until the CR is gone (the operator removes its finalizer)
  # before Terraform removes the operator Subscription.
  wait = true

  yaml_body = yamlencode({
    apiVersion = "integration.ibm.com/v1beta1"
    kind       = "PlatformNavigator"
    metadata = {
      name      = var.instance_name
      namespace = var.namespace
      labels = {
        "backup.integration.ibm.com/component" = "platformnavigator"
      }
    }
    spec = merge({
      license = {
        accept  = var.license_accept
        license = var.license
      }
      replicas = var.replicas
      version  = var.integration_version
    }, var.spec_overrides)
  })
}

resource "null_resource" "wait_for_platform_ui" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.platform_navigator]

  triggers = {
    instance = kubectl_manifest.platform_navigator.uid
    spec     = sha256(kubectl_manifest.platform_navigator.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
    }
    command = <<-EOT
      set -u
      echo "Waiting for PlatformNavigator ${var.instance_name} to become Ready (Keycloak and PostgreSQL first; often 20-40 min)..."
      for i in $(seq 1 ${var.platform_ui_wait_retries}); do
        READY=$(kubectl get platformnavigators.integration.ibm.com ${var.instance_name} -n "$NS" \
          -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
        MSG=$(kubectl get platformnavigators.integration.ibm.com ${var.instance_name} -n "$NS" \
          -o jsonpath='{.status.conditions[?(@.type=="Ready")].message}' 2>/dev/null | cut -c1-120 || true)
        echo "Attempt $i: Ready = $${READY:-<none>} $${MSG:+($MSG)}"
        if [ "$READY" = "True" ]; then
          echo "Platform UI is ready."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out waiting for Platform UI. Check: kubectl describe platformnavigators.integration.ibm.com ${var.instance_name} -n $NS"
      exit 1
    EOT
  }
}

##############################################################################
# 5. Endpoints: read from the CR status after it is Ready
##############################################################################

data "kubernetes_resource" "platform_navigator" {
  depends_on = [null_resource.wait_for_platform_ui]

  api_version = "integration.ibm.com/v1beta1"
  kind        = "PlatformNavigator"

  metadata {
    name      = var.instance_name
    namespace = var.namespace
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
