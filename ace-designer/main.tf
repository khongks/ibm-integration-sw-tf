##############################################################################
# ace-designer: App Connect Designer instance
#
#   0. Check           is an App Connect operator already serving the namespace?
#   1-3. Operator      CatalogSource + OperatorGroup + Subscription (skipped if yes)
#   4. Designer        DesignerAuthoring CR, wait for Ready
#   5. Endpoints       read the UI URL from the CR status
#
# Works on its own, or next to ../ace-dashboard: if that module (or anything
# else) already installed the operator, it is reused and left untouched.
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
  # Expanded so the local-exec wait scripts use the same cluster as the providers.
  kubeconfig = pathexpand(var.kubeconfig_path)

  # Where the operator Subscription lives. Cluster-scoped when it isn't the
  # instance namespace (openshift-operators has the global OperatorGroup).
  op_ns          = coalesce(var.operator_namespace, var.namespace)
  cluster_scoped = local.op_ns != var.namespace

  # Set on the objects this module creates when it shares a namespace with an
  # operator it didn't install, so later plans can tell them apart.
  owner_label = { "ibm-integration-tf/owner" = "ace-designer" }

  catalog_manifests = local.install_operator ? data.kubectl_file_documents.catalog_sources[0].manifests : {}

  # Use the explicit override if set, otherwise take the CatalogSource name from the fetched YAML.
  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([
      for doc in values(local.catalog_manifests) : yamldecode(doc).metadata.name
      if yamldecode(doc).kind == "CatalogSource"
    ]), null),
    "appconnect-operator-catalogsource"
  )

  designer_storage = merge(
    { type = var.storage_type },
    var.storage_type == "persistent-claim" ? {
      class = var.storage_class
      size  = var.storage_size
    } : {}
  )

  # Always set explicitly. On a cluster with Platform UI the App Connect webhook
  # requires both to be on. null = automatic (see local.integration_keycloak).
  designer_keycloak = {
    authentication = { integrationKeycloak = { enabled = local.integration_keycloak } }
    authorization  = { integrationKeycloak = { enabled = local.integration_keycloak } }
  }
}

##############################################################################
# 0. Existing operator check
#    An ibm-appconnect CSV in the namespace (own-namespace install, or the copy
#    OLM makes for a cluster-wide install) or in openshift-operators means the
#    operator is already there, so steps 1-3 are skipped.
#    A Subscription carrying our owner label means this module installed it
#    earlier, so it keeps managing it instead of flipping to "skip".
##############################################################################

# One kubectl call at plan time (the kubernetes_resources data source can't
# list CSVs: the provider crashes on their mixed schemas).
data "external" "existing" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    NS="${var.namespace}"
    LABEL="ibm-integration-tf/owner=ace-designer"
    CSVS=$(for n in "$NS" openshift-operators; do
        kubectl get clusterserviceversions.operators.coreos.com -n "$n" -o name 2>/dev/null
      done | sed 's|.*/||' | grep '^ibm-appconnect\.' | sort -u | paste -sd, - || true)
    OWNED_SUB=$(kubectl get subscriptions.operators.coreos.com -n "${local.op_ns}" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    SECRET=$(kubectl get secret ibm-entitlement-key -n "$NS" -o name 2>/dev/null || true)
    OWNED_SECRET=$(kubectl get secret --field-selector metadata.name=ibm-entitlement-key -n "$NS" -l "$LABEL" -o name 2>/dev/null || true)
    KEYCLOAK_CRD=$(kubectl get crd integrationkeycloakclients.keycloak.integration.ibm.com -o name 2>/dev/null || true)
    printf '{"csvs":"%s","owned_sub":"%s","secret":"%s","owned_secret":"%s","keycloak_crd":"%s"}' \
      "$CSVS" "$OWNED_SUB" "$SECRET" "$OWNED_SECRET" "$KEYCLOAK_CRD"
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

  # When installing the operator, the secret is managed as in ace-dashboard.
  # When reusing one, an existing secret is shared with it and left alone.
  manage_secret = var.create_pull_secret && (local.install_operator || local.existing.secret == "" || local.existing.owned_secret != "")

  # Platform UI Keycloak: on when its CRD is on the cluster, unless set.
  platform_ui_present  = local.existing.keycloak_crd != ""
  cp4i_license         = startswith(var.license_use, "CloudPakForIntegration")
  integration_keycloak = coalesce(var.enable_integration_keycloak, local.platform_ui_present && local.cp4i_license)
}

##############################################################################
# 1. CatalogSource: fetched from the IBM CASE repo and applied
#    Same as: kubectl apply -f <catalog_sources_url>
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
  for_each  = local.catalog_manifests
  yaml_body = each.value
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

# kubectl_manifest works like `kubectl apply`: if the namespace already exists,
# Terraform adopts it instead of failing with "already exists".
# Skipped when an existing operator is reused: the namespace is shared with it.
resource "kubectl_manifest" "namespace" {
  count      = var.create_namespace && local.install_operator ? 1 : 0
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
# Uses apply semantics too, so an existing secret is adopted and updated
# (unless it belongs to an operator this module is reusing).
##############################################################################

resource "kubectl_manifest" "ibm_entitlement_key" {
  count      = local.manage_secret ? 1 : 0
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

##############################################################################
# OperatorGroup: restricts the operator to the target namespace
# Set create_operator_group = false if the namespace already has one
# (OLM fails when a namespace has more than one OperatorGroup).
##############################################################################

resource "kubectl_manifest" "operatorgroup" {
  count      = var.create_operator_group && local.install_operator && !local.cluster_scoped ? 1 : 0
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
  count = local.install_operator ? 1 : 0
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
      labels = merge(local.owner_label, {
        "backup.integration.ibm.com/component" = "subscription"
      })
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

# Runs in both cases: after a fresh install it waits for the new CSV, and when
# the operator was already there it confirms the existing CSV is Succeeded.
resource "null_resource" "wait_for_csv" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.subscription]

  triggers = {
    mode         = local.install_operator ? "install" : "existing"
    subscription = try(kubectl_manifest.subscription[0].yaml_body, "")
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      MODE       = local.install_operator ? "install" : "existing"
    }
    # In install mode, looks up the CSV the Subscription actually installed, so
    # a stale or second CSV in the namespace can't give a false Succeeded result.
    command = <<-EOT
      set -u
      if [ "$MODE" = "existing" ]; then
        echo "IBM App Connect operator already installed (${join(", ", local.existing_csvs)}), skipping operator install."
      fi
      echo "Waiting for IBM App Connect operator CSV to reach Succeeded..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        CSV=""
        CSV_NS=${local.op_ns}
        if [ "$MODE" = "install" ]; then
          CSV=$(kubectl get subscriptions.operators.coreos.com ibm-appconnect -n ${local.op_ns} \
            -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
        else
          for CSV_NS in ${var.namespace} openshift-operators; do
            CSV=$(kubectl get clusterserviceversions.operators.coreos.com -n "$CSV_NS" -o name 2>/dev/null \
              | sed 's|.*/||' | grep '^ibm-appconnect\.' | head -n1 || true)
            [ -n "$CSV" ] && break
          done
        fi
        PHASE=""
        if [ -n "$CSV" ]; then
          PHASE=$(kubectl get clusterserviceversions.operators.coreos.com "$CSV" -n "$CSV_NS" \
            -o jsonpath='{.status.phase}' 2>/dev/null || true)
        fi
        echo "Attempt $i: CSV = $${CSV:-<pending>}, phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Succeeded" ]; then
          echo "Operator CSV $CSV is ready."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out waiting for the operator CSV. Check: kubectl get sub,installplan,csv -n ${var.namespace}"
      exit 1
    EOT
  }
}

##############################################################################
# 4. DesignerAuthoring CR: the IBM App Connect Designer instance
##############################################################################

resource "kubectl_manifest" "ace_designer" {
  depends_on = [
    terraform_data.wait_for,
    null_resource.wait_for_csv,
    kubectl_manifest.ibm_entitlement_key,
  ]

  # On destroy, wait until the CR is gone (the operator removes its finalizer)
  # before Terraform removes the operator Subscription.
  wait = true

  yaml_body = yamlencode({
    apiVersion = "appconnect.ibm.com/v1beta1"
    kind       = "DesignerAuthoring"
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
      version                    = var.ace_version
      replicas                   = var.replicas
      designerFlowsOperationMode = var.designer_flows_operation_mode
      designerMappingAssist      = { enabled = var.enable_mapping_assist }
      couchdb                    = { storage = local.designer_storage }
    }, local.designer_keycloak)
  })

  lifecycle {
    precondition {
      condition     = local.integration_keycloak || !local.platform_ui_present || !local.cp4i_license
      error_message = "Platform UI is installed on this cluster and license_use is ${var.license_use}, so the App Connect webhook requires Designer to use its Keycloak. Set enable_integration_keycloak = true (or leave it unset), or use an AppConnectEnterprise* license_use."
    }
  }
}

resource "null_resource" "wait_for_designer" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.ace_designer]

  triggers = {
    designer = kubectl_manifest.ace_designer.uid
    spec     = sha256(kubectl_manifest.ace_designer.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      echo "Waiting for ACE Designer ${var.instance_name} to become Ready..."
      for i in $(seq 1 ${var.designer_wait_retries}); do
        PHASE=$(kubectl get designerauthorings.appconnect.ibm.com ${var.instance_name} \
          -n ${var.namespace} \
          -o jsonpath='{.status.phase}' 2>/dev/null || true)
        echo "Attempt $i: Designer phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Ready" ]; then
          echo "ACE Designer is ready."
          exit 0
        fi
        if [ "$PHASE" = "Failed" ]; then
          kubectl get designerauthorings.appconnect.ibm.com ${var.instance_name} -n ${var.namespace} -o jsonpath='{.status.conditions}' || true
          exit 1
        fi
        sleep 30
      done
      echo "Timed out waiting for ACE Designer. Check: kubectl describe designerauthorings.appconnect.ibm.com ${var.instance_name} -n ${var.namespace}"
      exit 1
    EOT
  }
}

##############################################################################
# 5. Designer endpoints: read from the CR status after it is Ready
##############################################################################

data "kubernetes_resource" "ace_designer" {
  depends_on = [null_resource.wait_for_designer]

  api_version = "appconnect.ibm.com/v1beta1"
  kind        = "DesignerAuthoring"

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
