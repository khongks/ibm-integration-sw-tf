##############################################################################
# cert-manager: cert-manager Operator for Red Hat OpenShift
#
#   0. Check           is cert-manager already running on the cluster?
#   1-3. Operator      Namespace + OperatorGroup + Subscription (skipped if yes)
#   4. Operands        wait for cert-manager, -webhook and -cainjector
#   5. ClusterIssuer   optional self-signed ClusterIssuer
#
# A prerequisite for API Connect, IBM Cloud Pak foundational services and the
# other IBM Integration modules. Only one cert-manager may run per cluster, so
# an existing one (Red Hat or IBM, OLM or Helm) is reused and left untouched.
##############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    kubectl = {
      source  = "gavinbunney/kubectl"
      version = "~> 1.14"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
}

locals {
  # Expanded so the local-exec scripts use the same cluster as the provider.
  kubeconfig = pathexpand(var.kubeconfig_path)

  owner       = "cert-manager"
  owner_label = { "ibm-integration-tf/owner" = local.owner }

  # Namespace the operator creates for cert-manager itself (fixed by the operator).
  operand_namespace = "cert-manager"
  operand_deployments = [
    "cert-manager",
    "cert-manager-webhook",
    "cert-manager-cainjector",
  ]
}

##############################################################################
# 0. Existing cert-manager check
#    Running = a Red Hat (cert-manager-operator.*) or IBM (ibm-cert-manager-
#    operator.*) CSV anywhere, or a cert-manager-webhook Deployment anywhere
#    (catches Helm installs). CRDs alone don't count: they can be leftovers.
#    A Subscription carrying our owner label means this module installed it
#    earlier, so it keeps managing it instead of flipping to "skip".
##############################################################################

data "external" "existing" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    LABEL="ibm-integration-tf/owner=${local.owner}"
    CSVS=$(kubectl get clusterserviceversions.operators.coreos.com -A --no-headers \
        -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name 2>/dev/null \
      | awk '$2 ~ /^(cert-manager-operator|ibm-cert-manager-operator)\./ {print $1"/"$2}' \
      | sort -u | paste -sd, - || true)
    WEBHOOK=$(kubectl get deployments -A --field-selector metadata.name=cert-manager-webhook --no-headers \
        -o custom-columns=NS:.metadata.namespace 2>/dev/null | head -n1 || true)
    CRD=$(kubectl get crd certificates.cert-manager.io -o name 2>/dev/null || true)
    OWNED_SUB=$(kubectl get subscriptions.operators.coreos.com -n "${var.operator_namespace}" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    SUB=$(kubectl get subscriptions.operators.coreos.com openshift-cert-manager-operator -n "${var.operator_namespace}" -o name 2>/dev/null || true)
    ISSUER=$(kubectl get clusterissuers.cert-manager.io "${var.cluster_issuer_name}" -o name 2>/dev/null || true)
    OWNED_ISSUER=$(kubectl get clusterissuers.cert-manager.io --field-selector metadata.name="${var.cluster_issuer_name}" -l "$LABEL" -o name 2>/dev/null || true)
    NS=$(kubectl get namespace "${var.operator_namespace}" -o name 2>/dev/null || true)
    OWNED_NS=$(kubectl get namespace --field-selector metadata.name="${var.operator_namespace}" -l "$LABEL" -o name 2>/dev/null || true)
    OG_COUNT=$(kubectl get operatorgroups.operators.coreos.com -n "${var.operator_namespace}" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    OWNED_OG=$(kubectl get operatorgroups.operators.coreos.com -n "${var.operator_namespace}" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    printf '{"csvs":"%s","webhook_ns":"%s","crd":"%s","owned_sub":"%s","sub":"%s","issuer":"%s","owned_issuer":"%s","ns":"%s","owned_ns":"%s","og_count":"%s","owned_og":"%s"}' \
      "$CSVS" "$WEBHOOK" "$CRD" "$OWNED_SUB" "$SUB" "$ISSUER" "$OWNED_ISSUER" "$NS" "$OWNED_NS" "$OG_COUNT" "$OWNED_OG"
  EOT
  ]
}

locals {
  existing       = data.external.existing.result
  existing_csvs  = compact(split(",", local.existing.csvs))
  running        = length(local.existing_csvs) > 0 || local.existing.webhook_ns != ""
  operator_owned = local.existing.owned_sub != ""

  install_operator = (
    var.operator_install == "always" ? true :
    var.operator_install == "never" ? false :
    !local.running || local.operator_owned
  )

  # Where cert-manager-webhook runs (for the readiness check when reusing).
  webhook_namespace = local.install_operator ? local.operand_namespace : coalesce(local.existing.webhook_ns, local.operand_namespace)

  # Never adopt (and later delete) anything someone else created: a namespace,
  # an OperatorGroup (OLM allows only one per namespace) or a ClusterIssuer.
  manage_namespace = local.install_operator && (local.existing.ns == "" || local.existing.owned_ns != "")
  manage_og        = local.install_operator && var.create_operator_group && (local.existing.og_count == "0" || local.existing.owned_og != "")
  manage_issuer    = var.create_cluster_issuer && (local.existing.issuer == "" || local.existing.owned_issuer != "")
}

##############################################################################
# 1. Namespace for the operator
##############################################################################

# Created only if it doesn't exist yet; an existing namespace is used as is
# and never deleted.
resource "kubectl_manifest" "namespace" {
  count      = local.manage_namespace ? 1 : 0
  depends_on = [terraform_data.wait_for]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name   = var.operator_namespace
      labels = local.owner_label
    }
  })

  wait = true
}

##############################################################################
# 2. OperatorGroup: the Red Hat operator is installed in OwnNamespace mode
#    (it still manages cert-manager for the whole cluster). Skipped when the
#    namespace already has an OperatorGroup.
##############################################################################

resource "kubectl_manifest" "operatorgroup" {
  count      = local.manage_og ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1"
    kind       = "OperatorGroup"
    metadata = {
      name      = "cert-manager-operator-group"
      namespace = var.operator_namespace
      labels    = local.owner_label
    }
    spec = {
      targetNamespaces = [var.operator_namespace]
      upgradeStrategy  = "Default"
    }
  })
}

##############################################################################
# 3. Subscription: openshift-cert-manager-operator from redhat-operators
##############################################################################

# Removing a Subscription leaves its CSV (and the operator) running. This
# deletes the CSV and the operands on destroy, after the Subscription is gone.
# The cert-manager CRDs are kept: deleting them would delete every Certificate
# and Issuer on the cluster.
resource "null_resource" "uninstall_cleanup" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  triggers = {
    kubeconfig        = local.kubeconfig
    namespace         = var.operator_namespace
    operand_namespace = local.operand_namespace
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = self.triggers.kubeconfig
    }
    command = <<-EOT
      set -u
      NS="${self.triggers.namespace}"
      echo "Removing the cert-manager operator CSV from $NS..."
      kubectl delete clusterserviceversions.operators.coreos.com -n "$NS" \
        -l "operators.coreos.com/openshift-cert-manager-operator.$NS" --ignore-not-found --wait=true || true
      echo "Removing the cert-manager operands from ${self.triggers.operand_namespace}..."
      kubectl delete deployments -n "${self.triggers.operand_namespace}" \
        -l app.kubernetes.io/instance=cert-manager --ignore-not-found --wait=true || true
      exit 0
    EOT
  }
}

resource "kubectl_manifest" "subscription" {
  count = local.install_operator ? 1 : 0
  depends_on = [
    terraform_data.wait_for,
    kubectl_manifest.namespace,
    kubectl_manifest.operatorgroup,
    null_resource.uninstall_cleanup,
  ]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1alpha1"
    kind       = "Subscription"
    metadata = {
      name      = "openshift-cert-manager-operator"
      namespace = var.operator_namespace
      labels    = local.owner_label
    }
    spec = {
      channel             = var.channel
      installPlanApproval = var.install_plan_approval
      name                = "openshift-cert-manager-operator"
      source              = var.catalog_source
      sourceNamespace     = "openshift-marketplace"
    }
  })

  lifecycle {
    precondition {
      condition     = local.existing.sub == "" || local.operator_owned
      error_message = "Subscription openshift-cert-manager-operator already exists in ${var.operator_namespace} and wasn't created by this module. Adopting it would remove that cert-manager on destroy. Use operator_install = \"auto\" (reuse it) or another operator_namespace."
    }
  }
}

resource "null_resource" "wait_for_csv" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.subscription]

  triggers = {
    subscription = kubectl_manifest.subscription[0].yaml_body
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      NS="${var.operator_namespace}"
      echo "Waiting for the cert-manager operator CSV to reach Succeeded..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        CSV=$(kubectl get subscriptions.operators.coreos.com openshift-cert-manager-operator -n "$NS" \
          -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
        PHASE=""
        if [ -n "$CSV" ]; then
          PHASE=$(kubectl get clusterserviceversions.operators.coreos.com "$CSV" -n "$NS" \
            -o jsonpath='{.status.phase}' 2>/dev/null || true)
        fi
        echo "Attempt $i: CSV = $${CSV:-<pending>}, phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Succeeded" ]; then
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
# 4. Operands: cert-manager, cert-manager-webhook, cert-manager-cainjector
#    Runs in both cases: after an install it waits for the operator to deploy
#    them; when reusing an existing cert-manager it checks the webhook is up.
##############################################################################

resource "null_resource" "wait_for_cert_manager" {
  depends_on = [terraform_data.wait_for, null_resource.wait_for_csv]

  triggers = {
    mode = local.install_operator ? "install" : "existing"
    csv  = try(null_resource.wait_for_csv[0].id, "")
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      MODE       = local.install_operator ? "install" : "existing"
      NS         = local.webhook_namespace
    }
    command = <<-EOT
      set -u
      if [ "$MODE" = "install" ]; then
        DEPLOYS="${join(" ", local.operand_deployments)}"
      else
        echo "cert-manager already running (${join(", ", local.existing_csvs)}${local.existing.webhook_ns != "" ? " webhook in ${local.existing.webhook_ns}" : ""}), skipping operator install."
        DEPLOYS="cert-manager-webhook"
      fi
      echo "Waiting for $DEPLOYS in $NS to become Available..."
      for i in $(seq 1 ${var.operand_wait_retries}); do
        NOT_READY=""
        for d in $DEPLOYS; do
          AVAIL=$(kubectl get deployment "$d" -n "$NS" \
            -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)
          [ "$AVAIL" = "True" ] || NOT_READY="$NOT_READY $d"
        done
        echo "Attempt $i: not ready =$${NOT_READY:- <none>}"
        if [ -z "$NOT_READY" ]; then
          echo "cert-manager is ready."
          exit 0
        fi
        sleep 15
      done
      echo "Timed out waiting for cert-manager. Check: kubectl get deploy,pods -n $NS"
      exit 1
    EOT
  }
}

##############################################################################
# 5. Optional self-signed ClusterIssuer
#    Skipped if a ClusterIssuer with that name already exists and wasn't
#    created by this module.
##############################################################################

resource "kubectl_manifest" "cluster_issuer" {
  count      = local.manage_issuer ? 1 : 0
  depends_on = [terraform_data.wait_for, null_resource.wait_for_cert_manager]

  yaml_body = yamlencode({
    apiVersion = "cert-manager.io/v1"
    kind       = "ClusterIssuer"
    metadata = {
      name   = var.cluster_issuer_name
      labels = local.owner_label
    }
    spec = {
      selfSigned = {}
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
