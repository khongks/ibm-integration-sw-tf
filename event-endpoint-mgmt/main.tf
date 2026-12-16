##############################################################################
# event-endpoint-mgmt: IBM Event Endpoint Management (EEM) for IBM Integration
# Software 16.2.1
#
#   0. Checks          cert-manager, Platform UI Keycloak, StorageClass; is an
#                      ibm-eventendpointmanagement operator already there?
#   1-3. Operator      CatalogSource + Namespace/secret/OperatorGroup +
#                      Subscription (skipped if the operator already exists)
#   4. Manager         EventEndpointManagement CR, wait for Running
#   5. Gateway         EventGateway CR (optional), registered with the manager
#                      through the events.ibm.com/manager label; wait for Running
#
# CASE ibm-eventendpointmanagement 11.9.1 = operator 11.9.1 (channel v11.9).
# The manager and gateway specs follow the operator's own examples
# (alm-examples): license L-VCNK-GTT2F3 / CloudPakForIntegration*, and
# authType INTEGRATION_KEYCLOAK for the Platform UI Keycloak.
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

  owner       = "event-endpoint-mgmt"
  owner_label = { "ibm-integration-tf/owner" = local.owner }
  package     = "ibm-eventendpointmanagement"

  catalog_manifests = local.install_operator ? data.kubectl_file_documents.catalog_sources[0].manifests : {}

  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([
      for doc in values(local.catalog_manifests) : yamldecode(doc).metadata.name
      if yamldecode(doc).kind == "CatalogSource"
    ]), null),
    "ibm-eventendpointmanagement-catalog"
  )

  # The CASE version equals the operator version (CASE 11.9.1 = CSV v11.9.1).
  case_version = try(regex("/${local.package}/([0-9]+\\.[0-9]+\\.[0-9]+)/", var.catalog_sources_url)[0], "")
  expected_csv = local.case_version != "" ? "${local.package}.v${local.case_version}" : ""

  # Waits for $R in $NS: status.phase Running/Ready or a Ready=True condition.
  wait_running = <<-EOT
    set -u
    echo "Waiting for $R to be Running..."
    for i in $(seq 1 "$RETRIES"); do
      PHASE=$(kubectl get "$R" -n "$NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
      READY=$(kubectl get "$R" -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
      echo "Attempt $i: phase = $${PHASE:-<none>}, Ready = $${READY:-<none>}"
      case "$PHASE" in Running | Ready) echo "$R is $PHASE."; exit 0 ;; esac
      [ "$READY" = "True" ] && { echo "$R is Ready."; exit 0; }
      if [ "$PHASE" = "Failed" ]; then
        kubectl get "$R" -n "$NS" -o jsonpath='{range .status.conditions[*]}{.type}={.status}: {.message}{"\n"}{end}' || true
        exit 1
      fi
      sleep 30
    done
    echo "Timed out. Conditions:"
    kubectl get "$R" -n "$NS" -o jsonpath='{range .status.conditions[*]}{.type}={.status}: {.message}{"\n"}{end}' 2>/dev/null || true
    exit 1
  EOT

  license = {
    accept  = var.license_accept
    license = var.license
    metric  = var.license_metric
    use     = var.license_use
  }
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
    CSVS=$(for n in "$NS" openshift-operators; do
        kubectl get clusterserviceversions.operators.coreos.com -n "$n" -o name 2>/dev/null
      done | sed 's|.*/||' | grep '^${local.package}\.' | sort -u | paste -sd, - || true)
    SUB=$(kubectl get subscriptions.operators.coreos.com -n "${local.op_ns}" --field-selector metadata.name=${local.package} -o name 2>/dev/null | head -n1 || true)
    OWNED_SUB=$(kubectl get subscriptions.operators.coreos.com -n "${local.op_ns}" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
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
    KC=$(kubectl get crd integrationkeycloakclients.keycloak.integration.ibm.com -o name 2>/dev/null || true)
    SC=$(kubectl get storageclass "${var.storage_class}" -o name 2>/dev/null || true)
    printf '{"owned_sub_other":"%s","csvs":"%s","sub":"%s","owned_sub":"%s","ns":"%s","owned_ns":"%s","og_count":"%s","owned_og":"%s","secret":"%s","owned_secret":"%s","cert_manager":"%s","keycloak":"%s","storage_class":"%s"}' \
      "$OWNED_SUB_OTHER" "$CSVS" "$SUB" "$OWNED_SUB" "$NSX" "$OWNED_NS" "$OG_COUNT" "$OWNED_OG" "$SECRET" "$OWNED_SECRET" "$CM" "$KC" "$SC"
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
  # created. The EEM operator supports OwnNamespace, so an existing
  # OperatorGroup that targets this namespace works as is.
  manage_namespace = local.install_operator && var.create_namespace && (local.existing.ns == "" || local.existing.owned_ns != "")
  manage_og        = !local.cluster_scoped && local.install_operator && var.create_operator_group && (local.existing.og_count == "0" || local.existing.owned_og != "")
  manage_secret    = var.create_pull_secret && (local.existing.secret == "" || local.existing.owned_secret != "")

  # Login: the Platform UI Keycloak in platform mode, else local users.
  cp4i_license = startswith(var.license_use, "CloudPakForIntegration")
  auth_type    = coalesce(var.auth_type, local.existing.keycloak != "" && local.cp4i_license ? "INTEGRATION_KEYCLOAK" : "LOCAL")

  manager_spec = merge({
    authConfig = merge(
      { authType = local.auth_type },
      local.auth_type == "OIDC" ? { oidcConfig = var.oidc } : {}
    )
    storage = merge(
      { type = var.storage_type },
      var.storage_type == "persistent-claim" ? { storageClassName = var.storage_class } : {},
      var.storage_size != null ? { size = var.storage_size } : {}
    )
  }, var.manager_overrides)

  gateway_spec = merge({
    license          = local.license
    gatewayGroupName = var.gateway_group
    gatewayID        = var.gateway_id
    listeners = [{
      name = "listener"
      port = 8092
      groups = [merge(
        { name = "group", type = "EXPLICIT" },
        var.gateway_max_kafka_brokers != null ? { maxNumKafkaBrokers = var.gateway_max_kafka_brokers } : {}
      )]
    }]
  }, var.gateway_replicas != null ? { replicas = var.gateway_replicas } : {}, var.gateway_overrides)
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
      error_message = "cert-manager isn't running on the cluster. The EEM operator needs it: apply ../cert-manager first (or set require_cert_manager = false)."
    }
    precondition {
      condition     = local.auth_type != "INTEGRATION_KEYCLOAK" || local.existing.keycloak != "" || var.auth_type == "INTEGRATION_KEYCLOAK"
      error_message = "auth_type = INTEGRATION_KEYCLOAK needs the Platform UI Keycloak (../platform-ui)."
    }
    precondition {
      condition     = local.auth_type != "OIDC" || var.oidc != null
      error_message = "auth_type = OIDC needs oidc = { site, secretName, clientIDKey, clientSecretKey, ... }."
    }
    precondition {
      condition     = var.storage_type != "persistent-claim" || local.existing.storage_class != ""
      error_message = "StorageClass '${var.storage_class}' doesn't exist. Set storage_class to a block (RWO) class, e.g. ocs-storagecluster-ceph-rbd, or storage_type = \"ephemeral\"."
    }
    precondition {
      condition     = !local.install_operator || local.existing.sub == "" || local.operator_owned
      error_message = "Subscription ${local.package} already exists in ${local.op_ns} and wasn't created by this module. Use operator_install = \"auto\" or \"never\" to reuse it."
    }
    precondition {
      condition     = !local.manage_secret || local.existing.secret != "" || length(trimspace(var.entitlement_key)) > 0
      error_message = "ibm-entitlement-key doesn't exist in ${var.namespace}, so entitlement_key is required. Set it with: export TF_VAR_entitlement_key=<key>"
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

resource "kubectl_manifest" "catalog_source" {
  for_each   = local.catalog_manifests
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

  yaml_body = yamlencode(merge(yamldecode(each.value), {
    metadata = merge(yamldecode(each.value).metadata, { labels = local.owner_label })
  }))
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

resource "kubernetes_namespace_v1" "eem" {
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
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.eem, terraform_data.preflight]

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
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.eem]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1"
    kind       = "OperatorGroup"
    metadata = {
      name      = "ibm-eem-operatorgroup"
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = {
      targetNamespaces = [var.namespace]
    }
  })
}

##############################################################################
# 3. Subscription: ibm-eventendpointmanagement
##############################################################################

# Destroy-time cleanup: OLM leaves the CSV behind when a Subscription is
# deleted. CRDs are kept (deleting them would delete every EEM instance).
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
    kubernetes_namespace_v1.eem,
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
    }
    command = <<-EOT
      set -u
      if [ "$MODE" = "existing" ]; then
        echo "EEM operator already installed (${join(", ", local.existing_csvs)}), skipping operator install."
      fi
      echo "Waiting for the EEM operator CSV $${EXPECTED_CSV:-} to reach Succeeded..."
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
      echo "Timed out waiting for the operator CSV. Check: kubectl get sub,installplan,csv -n $OP_NS"
      exit 1
    EOT
  }
}

##############################################################################
# 4. EventEndpointManagement (manager)
##############################################################################

resource "kubectl_manifest" "eem" {
  depends_on = [
    terraform_data.wait_for,
    null_resource.wait_for_csv,
    kubectl_manifest.ibm_entitlement_key,
  ]

  # On destroy, wait until the operator has removed its finalizer.
  wait = true

  yaml_body = yamlencode({
    apiVersion = "events.ibm.com/v1beta1"
    kind       = "EventEndpointManagement"
    metadata = {
      name      = var.instance_name
      namespace = var.namespace
      labels = {
        "backup.events.ibm.com/component" = "eventendpointmanagement"
      }
    }
    spec = {
      license = local.license
      manager = local.manager_spec
    }
  })
}

resource "null_resource" "wait_for_eem" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.eem]

  triggers = {
    uid  = kubectl_manifest.eem.uid
    spec = sha256(kubectl_manifest.eem.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
      R          = "eventendpointmanagements.events.ibm.com/${var.instance_name}"
      RETRIES    = var.eem_wait_retries
    }
    command = local.wait_running
  }
}

data "kubernetes_resource" "eem" {
  depends_on = [null_resource.wait_for_eem]

  api_version = "events.ibm.com/v1beta1"
  kind        = "EventEndpointManagement"

  metadata {
    name      = var.instance_name
    namespace = var.namespace
  }
}

##############################################################################
# 5. EventGateway (optional)
##############################################################################

resource "kubectl_manifest" "gateway" {
  count = var.install_gateway ? 1 : 0
  depends_on = [
    terraform_data.wait_for,
    null_resource.wait_for_eem,
  ]

  wait = true

  yaml_body = yamlencode({
    apiVersion = "events.ibm.com/v1beta1"
    kind       = "EventGateway"
    metadata = {
      name      = var.gateway_name
      namespace = var.namespace
      labels = {
        "backup.events.ibm.com/component" = "eventgateway"
        # Operator-managed gateway: registers with this manager, no API key.
        "events.ibm.com/manager" = var.instance_name
      }
    }
    spec = local.gateway_spec
  })
}

resource "null_resource" "wait_for_gateway" {
  count      = var.install_gateway ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.gateway]

  triggers = {
    uid  = kubectl_manifest.gateway[0].uid
    spec = sha256(kubectl_manifest.gateway[0].yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
      R          = "eventgateways.events.ibm.com/${var.gateway_name}"
      RETRIES    = var.gateway_wait_retries
    }
    command = local.wait_running
  }
}

data "kubernetes_resource" "gateway" {
  count      = var.install_gateway ? 1 : 0
  depends_on = [null_resource.wait_for_gateway]

  api_version = "events.ibm.com/v1beta1"
  kind        = "EventGateway"

  metadata {
    name      = var.gateway_name
    namespace = var.namespace
  }
}

##############################################################################
# 6. Post-install: register in API Connect as an Event Gateway Service (optional)
#    Runs the eventgateway step of the API Connect post-install script (same
#    Cloud Manager login and helpers). It changes the EventEndpointManagement CR
#    (spec.manager.apic, tls.trustedCertificates) with kubectl patch, outside the
#    fields this module sets, so later applies don't undo it.
##############################################################################

locals {
  # Unwrapped so count and the script log aren't sensitive; the password goes
  # back into the post-install module's sensitive admin_password.
  apic = nonsensitive(var.apic_integration)
}

module "apic_integration" {
  count  = local.apic.enabled ? 1 : 0
  source = "../api-connect/modules/post-install"

  kubeconfig_path   = var.kubeconfig_path
  namespace         = local.apic.apic_namespace
  steps             = ["eventgateway"]
  admin_password    = local.apic.admin_password
  admin_user        = local.apic.admin_user
  admin_realm       = local.apic.admin_realm
  availability_zone = local.apic.availability_zone
  insecure          = local.apic.insecure
  rerun             = local.apic.rerun
  upstream          = [null_resource.wait_for_eem[*].id, null_resource.wait_for_gateway[*].id, var.apic_wait_for]

  eventgateway = {
    namespace         = var.namespace
    instance_name     = var.instance_name
    gateway_name      = var.install_gateway ? var.gateway_name : null
    service_name      = local.apic.service_name
    mtls              = local.apic.mtls
    client_subject_dn = local.apic.client_subject_dn
    apic_ca_secret    = local.apic.apic_ca_secret
    jwks_url          = local.apic.jwks_url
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
