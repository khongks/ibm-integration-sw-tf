##############################################################################
# asset-repository: IBM Automation assets (AssetRepository) for CP4I 16.2.1
#
#   1. CatalogSource   ibm-integration-asset-repository CASE (fetched from GitHub)
#   2. Namespace, pull secret, OperatorGroup (each optional)
#   3. Subscription    ibm-integration-asset-repository, then wait for the CSV
#   4. AssetRepository CR, then wait for Ready
#
# Every Kubernetes object uses kubectl_manifest (`kubectl apply` semantics), so
# objects that already exist are adopted instead of failing with "already exists".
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
      version = ">= 2.25.0, < 4.0.0"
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
  kubeconfig = pathexpand(var.kubeconfig_path)

  # Where the operator Subscription lives. Cluster-scoped when it isn't the
  # instance namespace (openshift-operators has the global OperatorGroup).
  op_ns             = coalesce(var.operator_namespace, var.namespace)
  cluster_scoped    = local.op_ns != var.namespace
  catalog_manifests = data.kubectl_file_documents.catalog_sources.manifests

  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([
      for doc in values(local.catalog_manifests) : yamldecode(doc).metadata.name
      if yamldecode(doc).kind == "CatalogSource"
    ]), null),
    "ibm-integration-asset-repository-catalog"
  )

  # Volume settings: class is required, size only if set.
  asset_data_volume = merge(
    { class = var.asset_data_storage_class },
    var.asset_data_storage_size != null ? { size = var.asset_data_storage_size } : {}
  )
  couch_volume = merge(
    { class = var.couch_storage_class },
    var.couch_storage_size != null ? { size = var.couch_storage_size } : {}
  )
}

##############################################################################
# Prerequisite check: Platform UI in the namespace
##############################################################################

data "kubernetes_resources" "platform_navigators" {
  count = var.require_platform_ui ? 1 : 0

  api_version = "integration.ibm.com/v1beta1"
  kind        = "PlatformNavigator"
  namespace   = var.namespace
}

locals {
  platform_ui_count = var.require_platform_ui ? length(data.kubernetes_resources.platform_navigators[0].objects) : 0
}

##############################################################################
# 1. CatalogSource
##############################################################################

data "http" "catalog_sources" {
  url = var.catalog_sources_url

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Failed to fetch ${var.catalog_sources_url} (HTTP ${self.status_code}). Check the CASE version in the URL."
    }
  }
}

data "kubectl_file_documents" "catalog_sources" {
  content = data.http.catalog_sources.response_body
}

resource "kubectl_manifest" "catalog_source" {
  for_each   = local.catalog_manifests
  depends_on = [terraform_data.wait_for]
  yaml_body  = each.value

  lifecycle {
    precondition {
      condition     = !var.require_platform_ui || local.platform_ui_count > 0
      error_message = "No PlatformNavigator (Platform UI) instance in namespace '${var.namespace}'. Automation assets is accessed and authenticated through Platform UI, so deploy Platform UI in this namespace first (see ../platform-ui), or set require_platform_ui = false to skip this check."
    }
  }
}

resource "null_resource" "wait_for_catalog" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.catalog_source]

  triggers = {
    catalog = sha256(data.http.catalog_sources.response_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      echo "Waiting for CatalogSource ${local.catalog_source_name} to become READY..."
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
# 2. Namespace, pull secret, OperatorGroup (each optional)
##############################################################################

resource "kubectl_manifest" "namespace" {
  count      = var.create_namespace ? 1 : 0
  depends_on = [terraform_data.wait_for]
  wait       = true

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata   = { name = var.namespace }
  })
}

resource "kubectl_manifest" "ibm_entitlement_key" {
  count      = var.entitlement_key != null ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  sensitive_fields = ["data"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "kubernetes.io/dockerconfigjson"
    metadata = {
      name      = "ibm-entitlement-key"
      namespace = var.namespace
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
  count      = var.create_operator_group && !local.cluster_scoped ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1"
    kind       = "OperatorGroup"
    metadata = {
      name      = "${var.namespace}-og"
      namespace = var.namespace
    }
    spec = {
      targetNamespaces = [var.namespace]
    }
  })
}

##############################################################################
# 3. Subscription
##############################################################################

resource "kubectl_manifest" "subscription" {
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
      name      = "ibm-integration-asset-repository"
      namespace = local.op_ns
    }
    spec = {
      channel             = var.channel
      installPlanApproval = var.install_plan_approval
      name                = "ibm-integration-asset-repository"
      source              = local.catalog_source_name
      sourceNamespace     = "openshift-marketplace"
    }
  })
}

resource "null_resource" "wait_for_csv" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.subscription]

  triggers = {
    subscription = kubectl_manifest.subscription.yaml_body
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      echo "Waiting for the Automation assets operator CSV to reach Succeeded..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        CSV=$(kubectl get subscriptions.operators.coreos.com ibm-integration-asset-repository -n ${local.op_ns} \
          -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
        PHASE=""
        if [ -n "$CSV" ]; then
          PHASE=$(kubectl get clusterserviceversions.operators.coreos.com "$CSV" -n ${local.op_ns} \
            -o jsonpath='{.status.phase}' 2>/dev/null || true)
        fi
        echo "Attempt $i: CSV = $${CSV:-<pending>}, phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Succeeded" ]; then
          echo "Operator CSV $CSV is ready."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out. Check: kubectl get sub,installplan,csv -n ${local.op_ns}"
      kubectl get subscriptions.operators.coreos.com ibm-integration-asset-repository -n ${local.op_ns} \
        -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}' 2>/dev/null || true
      exit 1
    EOT
  }
}

##############################################################################
# 4. AssetRepository instance
##############################################################################

resource "kubectl_manifest" "asset_repository" {
  depends_on = [
    terraform_data.wait_for,
    null_resource.wait_for_csv,
    kubectl_manifest.ibm_entitlement_key,
  ]

  # On destroy, wait for the operator to remove its finalizer.
  wait = true

  yaml_body = yamlencode({
    apiVersion = "integration.ibm.com/v1beta1"
    kind       = "AssetRepository"
    metadata = {
      name      = var.instance_name
      namespace = var.namespace
    }
    spec = {
      license = {
        accept  = var.license_accept
        license = var.license
      }
      version = var.ar_version
      storage = {
        assetDataVolume = local.asset_data_volume
        couchVolume     = local.couch_volume
      }
    }
  })
}

resource "null_resource" "wait_for_asset_repository" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.asset_repository]

  triggers = {
    uid  = kubectl_manifest.asset_repository.uid
    spec = sha256(kubectl_manifest.asset_repository.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    # Accepts either status.phase=Ready or a Ready=True condition.
    command = <<-EOT
      set -u
      R="assetrepositories.integration.ibm.com/${var.instance_name}"
      echo "Waiting for AssetRepository ${var.instance_name} to become Ready..."
      for i in $(seq 1 ${var.ar_wait_retries}); do
        PHASE=$(kubectl get "$R" -n ${var.namespace} -o jsonpath='{.status.phase}' 2>/dev/null || true)
        READY=$(kubectl get "$R" -n ${var.namespace} -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
        echo "Attempt $i: phase = $${PHASE:-<none>}, Ready = $${READY:-<none>}"
        if [ "$PHASE" = "Ready" ] || [ "$READY" = "True" ]; then
          echo "AssetRepository is ready."
          exit 0
        fi
        if [ "$PHASE" = "Failed" ]; then
          kubectl get "$R" -n ${var.namespace} -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}' || true
          exit 1
        fi
        sleep 30
      done
      echo "Timed out. Conditions:"
      kubectl get "$R" -n ${var.namespace} -o jsonpath='{range .status.conditions[*]}{.type}={.status}: {.message}{"\n"}{end}' 2>/dev/null || true
      exit 1
    EOT
  }
}

data "kubernetes_resource" "asset_repository" {
  depends_on = [null_resource.wait_for_asset_repository]

  api_version = "integration.ibm.com/v1beta1"
  kind        = "AssetRepository"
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
