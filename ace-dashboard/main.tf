##############################################################################
# Providers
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
  # Expanded so the local-exec wait scripts use the same cluster as the providers.
  kubeconfig = pathexpand(var.kubeconfig_path)

  # Where the operator Subscription lives. Cluster-scoped when it isn't the
  # instance namespace (openshift-operators has the global OperatorGroup).
  op_ns          = coalesce(var.operator_namespace, var.namespace)
  cluster_scoped = local.op_ns != var.namespace

  catalog_manifests = data.kubectl_file_documents.catalog_sources.manifests

  # Use the explicit override if set, otherwise take the CatalogSource name from the fetched YAML.
  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([
      for doc in values(local.catalog_manifests) : yamldecode(doc).metadata.name
      if yamldecode(doc).kind == "CatalogSource"
    ]), null),
    "appconnect-operator-catalogsource"
  )

  dashboard_storage = merge(
    { type = var.storage_type },
    var.storage_type == "persistent-claim" ? {
      class = var.storage_class
      size  = var.storage_size
    } : {}
  )

  # Always set explicitly. On a cluster with Platform UI the App Connect webhook
  # requires both to be on ("You must enable both Authentication and
  # Authorization when using Cloud Pak for Integration").
  dashboard_keycloak = {
    authentication = { integrationKeycloak = { enabled = local.integration_keycloak } }
    authorization  = { integrationKeycloak = { enabled = local.integration_keycloak } }
  }
}

##############################################################################
# Platform UI Keycloak check (plan time)
#   enable_integration_keycloak = null turns Keycloak on when the Platform UI
#   Keycloak CRD is on the cluster.
##############################################################################

data "external" "platform_ui" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    CRD=$(kubectl get crd integrationkeycloakclients.keycloak.integration.ibm.com -o name 2>/dev/null || true)
    printf '{"keycloak_crd":"%s"}' "$CRD"
  EOT
  ]
}

locals {
  platform_ui_present  = data.external.platform_ui.result.keycloak_crd != ""
  cp4i_license         = startswith(var.license_use, "CloudPakForIntegration")
  integration_keycloak = coalesce(var.enable_integration_keycloak, local.platform_ui_present && local.cp4i_license)
}

resource "terraform_data" "keycloak_check" {
  input = local.integration_keycloak

  lifecycle {
    precondition {
      condition     = local.integration_keycloak || !local.platform_ui_present || !local.cp4i_license
      error_message = "Platform UI is installed on this cluster and license_use is ${var.license_use}, so the App Connect webhook requires the Dashboard to use its Keycloak. Set enable_integration_keycloak = true (or leave it unset), or use an AppConnectEnterprise* license_use."
    }
  }
}

##############################################################################
# 1. CatalogSource: fetched from the IBM CASE repo and applied
#    Same as: kubectl apply -f <catalog_sources_url>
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

resource "kubectl_manifest" "add_catalog_source" {
  depends_on = [terraform_data.wait_for]
  # Keyed by the resource's API path, so the keys stay stable if documents are reordered.
  for_each  = local.catalog_manifests
  yaml_body = each.value
}

resource "null_resource" "wait_for_catalog" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.add_catalog_source]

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
# 2. Namespace
##############################################################################

# kubectl_manifest works like `kubectl apply`: if the namespace already exists
# (created by hand, or left over after the state was lost), Terraform adopts it
# instead of failing with "already exists".
# Set create_namespace = false to skip managing the namespace altogether.
resource "kubectl_manifest" "namespace" {
  count      = var.create_namespace ? 1 : 0
  depends_on = [terraform_data.wait_for]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name = var.namespace
    }
  })

  # On destroy, wait until the namespace is gone so a quick re-apply doesn't
  # hit a namespace that is still Terminating.
  wait = true
}

##############################################################################
# IBM Entitlement Key: image pull secret for cp.icr.io
# Uses apply semantics too, so an existing secret is adopted and updated.
# Set create_pull_secret = false when the namespace already has one that
# another module owns (e.g. the Platform UI namespace).
##############################################################################

resource "kubectl_manifest" "ibm_entitlement_key" {
  count      = var.create_pull_secret ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  # Keep the pull secret contents out of plan output.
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

##############################################################################
# OperatorGroup: restricts the operator to the target namespace
# Set create_operator_group = false if the namespace already has one
# (OLM fails when a namespace has more than one OperatorGroup).
##############################################################################

moved {
  from = kubectl_manifest.ibm_entitlement_key
  to   = kubectl_manifest.ibm_entitlement_key[0]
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
# 3. Subscription: installs the IBM App Connect operator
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
      name      = "ibm-appconnect"
      namespace = local.op_ns
      labels = {
        "backup.integration.ibm.com/component" = "subscription"
      }
    }
    spec = {
      channel             = var.channel
      installPlanApproval = var.install_plan_approval
      name                = "ibm-appconnect"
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
    # Looks up the CSV the Subscription actually installed, so a stale or
    # second CSV in the namespace can't give a false Succeeded result.
    command = <<-EOT
      set -u
      echo "Waiting for IBM App Connect operator CSV to reach Succeeded..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        CSV=$(kubectl get subscriptions.operators.coreos.com ibm-appconnect -n ${local.op_ns} \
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
      echo "Timed out waiting for the operator CSV. Check: kubectl get sub,installplan,csv -n ${local.op_ns}"
      exit 1
    EOT
  }
}

##############################################################################
# 4. Dashboard CR: the IBM App Connect Dashboard instance
##############################################################################

resource "kubectl_manifest" "ace_dashboard" {
  depends_on = [
    terraform_data.wait_for,
    terraform_data.keycloak_check,
    null_resource.wait_for_csv,
    kubectl_manifest.ibm_entitlement_key,
  ]

  # On destroy, wait until the CR is gone (the operator removes its finalizer)
  # before Terraform removes the operator Subscription.
  wait = true

  yaml_body = yamlencode({
    apiVersion = "appconnect.ibm.com/v1beta1"
    kind       = "Dashboard"
    metadata = {
      name      = var.instance_name
      namespace = var.namespace
    }
    spec = merge({
      license = {
        accept  = var.license_accept
        license = var.license
        use     = var.license_use
      }
      version     = var.ace_version
      replicas    = var.replicas
      displayMode = "IntegrationRuntimes"
      api         = { enabled = var.enable_api }
      storage     = local.dashboard_storage
    }, local.dashboard_keycloak)
  })
}

resource "null_resource" "wait_for_dashboard" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.ace_dashboard]

  triggers = {
    dashboard = kubectl_manifest.ace_dashboard.uid
    spec      = sha256(kubectl_manifest.ace_dashboard.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      echo "Waiting for ACE Dashboard ${var.instance_name} to become Ready..."
      for i in $(seq 1 ${var.dashboard_wait_retries}); do
        PHASE=$(kubectl get dashboards.appconnect.ibm.com ${var.instance_name} \
          -n ${var.namespace} \
          -o jsonpath='{.status.phase}' 2>/dev/null || true)
        echo "Attempt $i: Dashboard phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Ready" ]; then
          echo "ACE Dashboard is ready."
          exit 0
        fi
        if [ "$PHASE" = "Failed" ]; then
          kubectl get dashboards.appconnect.ibm.com ${var.instance_name} -n ${var.namespace} -o jsonpath='{.status.conditions}' || true
          exit 1
        fi
        sleep 30
      done
      echo "Timed out waiting for ACE Dashboard. Check: kubectl describe dashboards.appconnect.ibm.com ${var.instance_name} -n ${var.namespace}"
      exit 1
    EOT
  }
}

##############################################################################
# 5. Dashboard endpoints: read from the CR status after it is Ready
##############################################################################

data "kubernetes_resource" "ace_dashboard" {
  depends_on = [null_resource.wait_for_dashboard]

  api_version = "appconnect.ibm.com/v1beta1"
  kind        = "Dashboard"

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
