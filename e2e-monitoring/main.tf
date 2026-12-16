##############################################################################
# e2e-monitoring: IBM Integration Software end-to-end monitoring (Monitoring)
#
#   0. Checks          cert-manager and Platform UI present? Is an
#                      ibm-integration-monitoring operator already there?
#   1-3. Operator      CatalogSource + Namespace/secret/OperatorGroup +
#                      Subscription (skipped if the operator already exists)
#   4. Monitoring      Monitoring CR (UI, OTel collector, OpenSearch), wait for Ready
#   5. Trace clients   optional: per-namespace ServiceAccount + "e2em" token
#                      secret + RoleBinding, and the service-CA ConfigMap that
#                      queue managers / integration runtimes use to send traces
#
# CASE ibm-integration-monitoring 1.0.3 = operator 1.0.3 (channel v1.0) =
# Monitoring version 12.4.17. (IBM Integration Software 16.2.1 lists CASE
# 1.0.2 = Monitoring 12.4.13; same channel, so 1.0.2 upgrades in place.)
# Docs: https://www.ibm.com/docs/en/cloud-paks/cp-integration/16.2.1?topic=operators-installing-by-using-cli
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

  owner       = "e2e-monitoring"
  owner_label = { "ibm-integration-tf/owner" = local.owner }
  package     = "ibm-integration-monitoring"

  catalog_manifests = local.install_operator ? data.kubectl_file_documents.catalog_sources[0].manifests : {}

  # Use the explicit override if set, otherwise take the CatalogSource name from the fetched YAML.
  catalog_source_name = coalesce(
    var.catalog_source_name,
    try(one([
      for doc in values(local.catalog_manifests) : yamldecode(doc).metadata.name
      if yamldecode(doc).kind == "CatalogSource"
    ]), null),
    "ibm-integration-monitoring-catalog"
  )

  # The CASE version equals the operator version (CASE 1.0.3 = CSV v1.0.3).
  case_version = try(regex("/${local.package}/([0-9]+\\.[0-9]+\\.[0-9]+)/", var.catalog_sources_url)[0], "")
  expected_csv = local.case_version != "" ? "${local.package}.v${local.case_version}" : ""

  # Sizing profiles, taken from the operator's own examples (alm-examples).
  profiles = {
    small = {
      collector = { replicas = 1, cpu = "500m", memory = "3Gi" }
      datastore = { replicas = 1, cpu = "500m", memory = "2Gi", data = "2Gi", deployment = "2Gi" }
      ui        = { replicas = 1, cpu = "500m", memory = "2Gi" }
    }
    medium = {
      collector = { replicas = 2, cpu = "700m", memory = "3Gi" }
      datastore = { replicas = 3, cpu = "1", memory = "3Gi", data = "16Gi", deployment = "4Gi" }
      ui        = { replicas = 1, cpu = "600m", memory = "3Gi" }
    }
    large = {
      collector = { replicas = 3, cpu = "800m", memory = "4Gi" }
      datastore = { replicas = 3, cpu = "2", memory = "4Gi", data = "60Gi", deployment = "10Gi" }
      ui        = { replicas = 2, cpu = "700m", memory = "4Gi" }
    }
  }
  profile = local.profiles[var.size]

  res = { for k, v in local.profile : k => {
    limits   = { cpu = v.cpu, memory = v.memory }
    requests = { cpu = v.cpu, memory = v.memory }
  } }

  configurations = merge(
    var.data_retention_days != null ? { monitoringDataRetention = var.data_retention_days } : {},
    var.rule_violation_schedule != null ? { ruleViolation = { schedule = var.rule_violation_schedule } } : {},
  )

  monitoring_spec = merge({
    license = {
      accept  = var.license_accept
      license = var.license
    }
    version = var.monitoring_version
    collector = {
      replicas  = local.profile.collector.replicas
      resources = local.res.collector
    }
    ui = merge({
      replicas  = local.profile.ui.replicas
      resources = local.res.ui
      }, var.ui_route_host != null ? {
      route = { host = var.ui_route_host }
    } : {})
    datastore = {
      replicas  = local.profile.datastore.replicas
      resources = local.res.datastore
      storage = {
        class      = var.storage_class
        data       = { size = coalesce(var.data_storage_size, local.profile.datastore.data) }
        deployment = { size = coalesce(var.deployment_storage_size, local.profile.datastore.deployment) }
      }
    }
  }, length(local.configurations) > 0 ? { configurations = local.configurations } : {}, var.spec_overrides)

  # Role the operator creates in the monitoring namespace; trace clients bind to it.
  traces_role = "${var.instance_name}-e2em-traces"
}

##############################################################################
# 0. Checks
#    An ibm-integration-monitoring CSV in the namespace (or a copied one in
#    openshift-operators) means the operator is already there, so steps 1-3
#    are skipped. A Subscription carrying our owner label means this module
#    installed it, so it keeps managing it.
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
    PN=$(kubectl get crd integrationkeycloakclients.keycloak.integration.ibm.com -o name 2>/dev/null || true)
    SC=$(kubectl get storageclass "${var.storage_class}" -o name 2>/dev/null || true)
    printf '{"owned_sub_other":"%s","csvs":"%s","sub":"%s","owned_sub":"%s","ns":"%s","owned_ns":"%s","og_count":"%s","owned_og":"%s","secret":"%s","owned_secret":"%s","cert_manager":"%s","platform_ui":"%s","storage_class":"%s"}' \
      "$OWNED_SUB_OTHER" "$CSVS" "$SUB" "$OWNED_SUB" "$NSX" "$OWNED_NS" "$OG_COUNT" "$OWNED_OG" "$SECRET" "$OWNED_SECRET" "$CM" "$PN" "$SC"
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
  # created. OLM allows only one OperatorGroup per namespace; the monitoring
  # operator supports OwnNamespace, so an existing OperatorGroup that targets
  # this namespace (for example the Platform UI one) works as is.
  manage_namespace = local.install_operator && var.create_namespace && (local.existing.ns == "" || local.existing.owned_ns != "")
  manage_og        = !local.cluster_scoped && local.install_operator && var.create_operator_group && (local.existing.og_count == "0" || local.existing.owned_og != "")

  # The pull secret is managed when it's missing (or ours). An existing one
  # from someone else (for example Platform UI's) is shared and left alone.
  manage_secret = var.create_pull_secret && (local.existing.secret == "" || local.existing.owned_secret != "")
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
      error_message = "cert-manager isn't running on the cluster. End-to-end monitoring needs it: apply ../cert-manager first (or set require_cert_manager = false)."
    }
    precondition {
      condition     = !var.require_platform_ui || local.existing.platform_ui != ""
      error_message = "Platform UI isn't installed (no IntegrationKeycloakClient CRD). End-to-end monitoring registers its UI with the Platform UI Keycloak: apply ../platform-ui first, in the same namespace (or set require_platform_ui = false)."
    }
    precondition {
      condition     = local.existing.storage_class != ""
      error_message = "StorageClass '${var.storage_class}' doesn't exist. Set storage_class to a block (RWO) class, e.g. ocs-storagecluster-ceph-rbd."
    }
    precondition {
      condition     = !local.install_operator || local.existing.sub == "" || local.operator_owned
      error_message = "Subscription ${local.package} already exists in ${var.namespace} and wasn't created by this module. Use operator_install = \"auto\" or \"never\" to reuse it."
    }
  }
}

##############################################################################
# 1. CatalogSource: fetched from the IBM CASE repo and applied
#    Same as: oc apply -f <catalog_sources_url>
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
  # Keyed by the resource's API path, so the keys stay stable if documents are reordered.
  for_each   = local.catalog_manifests
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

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

resource "kubernetes_namespace_v1" "monitoring" {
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

# Image pull secret for cp.icr.io (OpenSearch, collector and UI images).
resource "kubectl_manifest" "ibm_entitlement_key" {
  count      = local.manage_secret ? 1 : 0
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.monitoring, terraform_data.preflight]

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
  depends_on = [terraform_data.wait_for, kubernetes_namespace_v1.monitoring]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1"
    kind       = "OperatorGroup"
    metadata = {
      name      = "ibm-integration-operatorgroup"
      namespace = var.namespace
      labels = merge(local.owner_label, {
        "backup.integration.ibm.com/component" = "operatorgroup"
      })
    }
    spec = {
      targetNamespaces = [var.namespace]
    }
  })
}

##############################################################################
# 3. Subscription: ibm-integration-monitoring
##############################################################################

# Destroy-time cleanup: OLM leaves the CSV behind when a Subscription is
# deleted. CRDs are kept (deleting them would delete every Monitoring CR).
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
    kubernetes_namespace_v1.monitoring,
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
        echo "End-to-end monitoring operator already installed (${join(", ", local.existing_csvs)}), skipping operator install."
      fi
      echo "Waiting for the end-to-end monitoring operator CSV $${EXPECTED_CSV:-} to reach Succeeded..."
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
# 4. Monitoring CR: UI + OTel collector + OpenSearch datastore
##############################################################################

resource "kubectl_manifest" "monitoring" {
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
    kind       = "Monitoring"
    metadata = {
      name      = var.instance_name
      namespace = var.namespace
      labels = {
        "backup.integration.ibm.com/component" = "monitoring"
      }
    }
    spec = local.monitoring_spec
  })
}

resource "null_resource" "wait_for_monitoring" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.monitoring]

  triggers = {
    instance = kubectl_manifest.monitoring.uid
    spec     = sha256(kubectl_manifest.monitoring.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
    }
    command = <<-EOT
      set -u
      R=monitorings.integration.ibm.com/${var.instance_name}
      # Deployments the operator creates for this instance (collector, UI, ...).
      # They are owned indirectly (via Component CRs), so match by name prefix.
      PREFIX="${var.instance_name}-e2em-"
      NEEDED=3   # consecutive healthy checks, so a transient Ready=True doesn't count
      OK=0
      echo "Waiting for Monitoring ${var.instance_name} and its workloads (OpenSearch, collector, UI; often 10-20 min)..."
      for i in $(seq 1 ${var.monitoring_wait_retries}); do
        J=$(kubectl get "$R" -n "$NS" -o jsonpath='{.metadata.generation}|{.status.observedGeneration}|{.status.conditions[?(@.type=="Ready")].status}|{.status.conditions[?(@.type=="Pending")].status}|{.status.conditions[?(@.type=="Pending")].message}' 2>/dev/null || true)
        IFS='|' read -r GEN OBS READY PENDING PMSG <<<"$J"

        # Every matching Deployment must have all replicas updated and available.
        DEPLOYS=$(kubectl get deploy -n "$NS" -o jsonpath='{range .items[*]}{.metadata.name} {.spec.replicas} {.status.updatedReplicas} {.status.availableReplicas}{"\n"}{end}' 2>/dev/null | grep "^$PREFIX" || true)
        NDEP=0; NOTREADY=""
        while read -r NAME WANT UPD AVAIL; do
          [ -z "$NAME" ] && continue
          NDEP=$((NDEP+1))
          if [ "$${UPD:-0}" != "$WANT" ] || [ "$${AVAIL:-0}" != "$WANT" ]; then
            NOTREADY="$NOTREADY $${NAME#$PREFIX}($${AVAIL:-0}/$WANT)"
          fi
        done <<<"$DEPLOYS"

        if [ -n "$GEN" ] && [ "$GEN" = "$OBS" ] && [ "$READY" = "True" ] && [ "$PENDING" != "True" ] \
           && [ "$NDEP" -gt 0 ] && [ -z "$NOTREADY" ]; then
          OK=$((OK+1))
        else
          OK=0
        fi

        echo "Attempt $i: gen=$${GEN:-?}/observed=$${OBS:-?} Ready=$${READY:-<none>} Pending=$${PENDING:-<none>}$${PMSG:+ ($(echo "$PMSG" | cut -c1-80))} deployments=$NDEP$${NOTREADY:+ waiting:$NOTREADY} healthy=$OK/$NEEDED"
        if [ "$OK" -ge "$NEEDED" ]; then
          echo "End-to-end monitoring is ready."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out waiting for end-to-end monitoring. Check: kubectl describe $R -n $NS; kubectl get deploy,pods -n $NS | grep e2em"
      exit 1
    EOT
  }
}

data "kubernetes_resource" "monitoring" {
  depends_on = [null_resource.wait_for_monitoring]

  api_version = "integration.ibm.com/v1beta1"
  kind        = "Monitoring"

  metadata {
    name      = var.instance_name
    namespace = var.namespace
  }
}

##############################################################################
# 5. Trace clients (optional)
#    For each namespace that runs queue managers / integration runtimes /
#    gateways to be traced (docs: "Creating a service account for
#    authentication"):
#      - ServiceAccount + long-lived token Secret "e2em" in that namespace
#      - RoleBinding in the monitoring namespace to <instance>-e2em-traces
#      - optional ConfigMap with the OpenShift service CA injected
#        (key service-ca.crt), mounted by queue managers for the collector TLS
#    The token is then read with the command in output trace_client_token_commands.
##############################################################################

resource "kubectl_manifest" "trace_sa" {
  for_each   = var.trace_clients
  depends_on = [terraform_data.wait_for, null_resource.wait_for_monitoring]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "ServiceAccount"
    metadata = {
      name      = each.value.service_account
      namespace = each.key
      labels    = local.owner_label
    }
  })
}

resource "kubectl_manifest" "trace_token" {
  for_each   = var.trace_clients
  depends_on = [terraform_data.wait_for, kubectl_manifest.trace_sa]

  # Kubernetes fills in the token; don't diff on it.
  ignore_fields = ["data"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "kubernetes.io/service-account-token"
    metadata = {
      name      = "e2em"
      namespace = each.key
      labels    = local.owner_label
      annotations = {
        "kubernetes.io/service-account.name" = each.value.service_account
      }
    }
  })
}

resource "kubectl_manifest" "trace_rolebinding" {
  for_each   = var.trace_clients
  depends_on = [terraform_data.wait_for, kubectl_manifest.trace_sa]

  yaml_body = yamlencode({
    apiVersion = "rbac.authorization.k8s.io/v1"
    kind       = "RoleBinding"
    metadata = {
      name      = "e2em-traces-${each.key}"
      namespace = var.namespace
      labels    = local.owner_label
    }
    subjects = [{
      kind      = "ServiceAccount"
      name      = each.value.service_account
      namespace = each.key
    }]
    roleRef = {
      apiGroup = "rbac.authorization.k8s.io"
      kind     = "Role"
      name     = local.traces_role
    }
  })
}

resource "kubectl_manifest" "trace_ca" {
  for_each   = { for k, v in var.trace_clients : k => v if v.create_ca_configmap }
  depends_on = [terraform_data.wait_for, null_resource.wait_for_monitoring]

  # The service-ca operator fills in data.service-ca.crt.
  ignore_fields = ["data"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "ConfigMap"
    metadata = {
      name      = each.value.ca_configmap_name
      namespace = each.key
      labels    = local.owner_label
      annotations = {
        "service.beta.openshift.io/inject-cabundle" = "true"
      }
    }
  })
}

##############################################################################
# Ordering hook for the root module (../main.tf): every resource here waits
# for var.wait_for (outputs of the modules installed before this one).
# Unused (null) when this folder is applied on its own.
##############################################################################

resource "terraform_data" "wait_for" {
  input = var.wait_for
}
