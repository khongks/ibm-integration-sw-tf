##############################################################################
# cp-foundational-services: IBM Cloud Pak foundational services 4.x
#
#   0. Check           cert-manager present? CS operator already in namespace?
#   1. CatalogSource   opencloud-operators from the IBM CASE (skipped if yes)
#   2-3. Operator      Namespace + OperatorGroup + Subscription
#   4. CommonService   accept the license, set namespaces and size, wait until
#                      ODLM is installed and the CR is Succeeded
#   5. Operands        optional OperandRequest (e.g. ibm-im-operator)
#
# "Simple" topology: the operator and its services share one namespace, like
# IBM's setup_tenant.sh --operator-namespace <ns> without --services-namespace.
# Needs cert-manager first (../cert-manager). License Service is separate
# (../lic-service) and optional.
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
  # Expanded so the local-exec scripts use the same cluster as the provider.
  kubeconfig = pathexpand(var.kubeconfig_path)

  owner       = "cp-foundational-services"
  owner_label = { "ibm-integration-tf/owner" = local.owner }
}

##############################################################################
# 0. Checks (one kubectl script at plan time)
#    - an ibm-common-service-operator CSV in the namespace (or a copied one in
#      openshift-operators) means the operator is already there: steps 1-4 are
#      skipped and it is reused. Our owner label on the Subscription means this
#      module installed it, so it keeps managing it.
#    - cert-manager must be running (Red Hat or IBM CSV, or its webhook).
#    - the namespace, OperatorGroup and CatalogSource are only managed if this
#      module created them.
##############################################################################

data "external" "existing" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    NS="${var.namespace}"
    LABEL="ibm-integration-tf/owner=${local.owner}"
    ALL_CS=$(kubectl get clusterserviceversions.operators.coreos.com -A --no-headers \
        -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name 2>/dev/null \
      | awk '$2 ~ /^ibm-common-service-operator\./ {print $1"/"$2}' | sort -u || true)
    CSVS=$(echo "$ALL_CS" | awk -F/ -v ns="$NS" '$1==ns || $1=="openshift-operators" {print $2}' | sort -u | paste -sd, - || true)
    OTHER=$(echo "$ALL_CS" | awk -F/ -v ns="$NS" 'NF==2 && $1!=ns && $1!="openshift-operators"' | paste -sd, - || true)
    SUB=$(kubectl get subscriptions.operators.coreos.com ibm-common-service-operator -n "$NS" -o name 2>/dev/null || true)
    OWNED_SUB=$(kubectl get subscriptions.operators.coreos.com -n "$NS" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    NSX=$(kubectl get namespace "$NS" -o name 2>/dev/null || true)
    OWNED_NS=$(kubectl get namespace --field-selector metadata.name="$NS" -l "$LABEL" -o name 2>/dev/null || true)
    OG_COUNT=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    OWNED_OG=$(kubectl get operatorgroups.operators.coreos.com -n "$NS" -l "$LABEL" -o name 2>/dev/null | head -n1 || true)
    CAT=$(kubectl get catalogsources.operators.coreos.com "${var.catalog_source_name}" -n openshift-marketplace \
        -o jsonpath='{.spec.displayName}' 2>/dev/null || true)
    [ -z "$CAT" ] && kubectl get catalogsources.operators.coreos.com "${var.catalog_source_name}" -n openshift-marketplace >/dev/null 2>&1 && CAT="${var.catalog_source_name}"
    OWNED_CAT=$(kubectl get catalogsources.operators.coreos.com --field-selector metadata.name="${var.catalog_source_name}" -n openshift-marketplace -l "$LABEL" -o name 2>/dev/null || true)
    CM=$(kubectl get clusterserviceversions.operators.coreos.com -A --no-headers -o custom-columns=NAME:.metadata.name 2>/dev/null \
      | grep -E '^(cert-manager-operator|ibm-cert-manager-operator)\.' | head -n1 || true)
    [ -z "$CM" ] && CM=$(kubectl get deployments -A --field-selector metadata.name=cert-manager-webhook --no-headers \
        -o custom-columns=NS:.metadata.namespace 2>/dev/null | head -n1 || true)
    printf '{"csvs":"%s","other":"%s","sub":"%s","owned_sub":"%s","ns":"%s","owned_ns":"%s","og_count":"%s","owned_og":"%s","catalog":"%s","owned_catalog":"%s","cert_manager":"%s"}' \
      "$CSVS" "$OTHER" "$SUB" "$OWNED_SUB" "$NSX" "$OWNED_NS" "$OG_COUNT" "$OWNED_OG" "$CAT" "$OWNED_CAT" "$CM"
  EOT
  ]
}

locals {
  existing       = data.external.existing.result
  existing_csvs  = compact(split(",", local.existing.csvs))
  other_csvs     = compact(split(",", local.existing.other))
  operator_owned = local.existing.owned_sub != ""

  install_operator = (
    var.operator_install == "always" ? true :
    var.operator_install == "never" ? false :
    length(local.existing_csvs) == 0 || local.operator_owned
  )

  # Never adopt (and later delete) what someone else created.
  manage_catalog   = local.install_operator && (local.existing.catalog == "" || local.existing.owned_catalog != "")
  manage_namespace = local.install_operator && (local.existing.ns == "" || local.existing.owned_ns != "")
  manage_og        = local.install_operator && var.create_operator_group && (local.existing.og_count == "0" || local.existing.owned_og != "")

  catalog_manifests = local.manage_catalog ? data.kubectl_file_documents.catalog_sources[0].manifests : {}
}

resource "terraform_data" "preflight" {
  depends_on = [terraform_data.wait_for]
  input      = local.install_operator

  lifecycle {
    precondition {
      condition     = !var.require_cert_manager || local.existing.cert_manager != ""
      error_message = "cert-manager isn't running on the cluster. Foundational services 4.x needs it: apply ../cert-manager first (or set require_cert_manager = false)."
    }
    precondition {
      condition     = !local.install_operator || local.existing.sub == "" || local.operator_owned
      error_message = "Subscription ibm-common-service-operator already exists in ${var.namespace} and wasn't created by this module. Use operator_install = \"auto\" to reuse it, or another namespace."
    }
  }
}

##############################################################################
# 1. CatalogSource: fetched from the IBM CASE repo and applied
#    Same as: kubectl apply -f <catalog_sources_url>
#    An existing opencloud-operators that this module didn't create is reused
#    as is (another Cloud Pak may depend on it).
##############################################################################

data "http" "catalog_sources" {
  count = local.manage_catalog ? 1 : 0
  url   = var.catalog_sources_url

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Failed to fetch ${var.catalog_sources_url} (HTTP ${self.status_code}). Check the CASE version in the URL."
    }
    postcondition {
      condition     = strcontains(self.response_body, "name: ${var.catalog_source_name}")
      error_message = "${var.catalog_sources_url} doesn't define CatalogSource ${var.catalog_source_name}. Set catalog_source_name to the name in that file."
    }
  }
}

data "kubectl_file_documents" "catalog_sources" {
  count   = local.manage_catalog ? 1 : 0
  content = data.http.catalog_sources[0].response_body
}

resource "kubectl_manifest" "add_catalog_source" {
  for_each   = local.catalog_manifests
  depends_on = [terraform_data.wait_for]

  # Labelled so later plans know this module owns it.
  yaml_body = yamlencode(merge(yamldecode(each.value), {
    metadata = merge(yamldecode(each.value).metadata, { labels = local.owner_label })
  }))
}

resource "null_resource" "wait_for_catalog" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.add_catalog_source]

  triggers = {
    catalog = local.manage_catalog ? sha256(data.http.catalog_sources[0].response_body) : "existing"
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      echo "Waiting for CatalogSource ${var.catalog_source_name} to become READY..."
      for i in $(seq 1 ${var.catalog_wait_retries}); do
        STATUS=$(kubectl get catalogsources.operators.coreos.com ${var.catalog_source_name} \
          -n openshift-marketplace \
          -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null || true)
        echo "Attempt $i: CatalogSource state = $${STATUS:-<none>}"
        if [ "$STATUS" = "READY" ]; then
          echo "CatalogSource is ready."
          exit 0
        fi
        sleep 15
      done
      echo "Timed out waiting for CatalogSource ${var.catalog_source_name}."
      exit 1
    EOT
  }
}

##############################################################################
# 2. Namespace and OperatorGroup (OwnNamespace, as setup_tenant.sh does)
##############################################################################

resource "kubectl_manifest" "namespace" {
  count      = local.manage_namespace ? 1 : 0
  depends_on = [terraform_data.wait_for, terraform_data.preflight]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name   = var.namespace
      labels = local.owner_label
    }
  })

  # On destroy, wait until the namespace is gone so a quick re-apply doesn't
  # hit a namespace that is still Terminating.
  wait = true
}

resource "kubectl_manifest" "operatorgroup" {
  count      = local.manage_og ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1"
    kind       = "OperatorGroup"
    metadata = {
      name      = "common-service"
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = {
      targetNamespaces = [var.namespace]
    }
  })
}

##############################################################################
# 3. Subscription: ibm-common-service-operator
#    The operator then installs ODLM (ibm-odlm) in the same namespace by
#    itself, once the license is accepted in step 4.
##############################################################################

# Removing a Subscription leaves its CSV running, and the ODLM Subscription
# the operator created isn't tracked by Terraform. On destroy (after our
# Subscription is gone) this removes ODLM's Subscription, the operator CSVs
# and the OperandRegistry/OperandConfig. CRDs and cluster-wide objects are
# kept; IBM's uninstall_tenant.sh does a full cleanup.
resource "null_resource" "uninstall_cleanup" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.namespace]

  triggers = {
    kubeconfig = local.kubeconfig
    namespace  = var.namespace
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
      echo "Removing foundational services operators from $NS..."
      kubectl delete operandconfigs.operator.ibm.com,operandregistries.operator.ibm.com common-service \
        -n "$NS" --ignore-not-found --wait=true --timeout=120s || true
      kubectl delete subscriptions.operators.coreos.com -n "$NS" \
        -l "operators.coreos.com/ibm-odlm.$NS" --ignore-not-found || true
      for pkg in ibm-common-service-operator ibm-odlm; do
        kubectl delete clusterserviceversions.operators.coreos.com -n "$NS" \
          -l "operators.coreos.com/$pkg.$NS" --ignore-not-found --wait=true || true
      done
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
    null_resource.wait_for_catalog,
    null_resource.uninstall_cleanup,
  ]

  yaml_body = yamlencode({
    apiVersion = "operators.coreos.com/v1alpha1"
    kind       = "Subscription"
    metadata = {
      name      = "ibm-common-service-operator"
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = {
      channel             = var.channel
      installPlanApproval = var.install_plan_approval
      name                = "ibm-common-service-operator"
      source              = var.catalog_source_name
      sourceNamespace     = "openshift-marketplace"
    }
  })
}

# Runs in both cases: after an install it waits for the new CSV; when the
# operator was already there it checks that the existing CSV is Succeeded.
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
      NS         = var.namespace
    }
    command = <<-EOT
      set -u
      if [ "$MODE" = "existing" ]; then
        echo "Foundational services operator already installed (${join(", ", local.existing_csvs)}), skipping operator install."
      fi
      echo "Waiting for the ibm-common-service-operator CSV to reach Succeeded..."
      for i in $(seq 1 ${var.csv_wait_retries}); do
        CSV=""
        CSV_NS=$NS
        if [ "$MODE" = "install" ]; then
          CSV=$(kubectl get subscriptions.operators.coreos.com ibm-common-service-operator -n "$NS" \
            -o jsonpath='{.status.installedCSV}' 2>/dev/null || true)
        else
          for CSV_NS in "$NS" openshift-operators; do
            CSV=$(kubectl get clusterserviceversions.operators.coreos.com -n "$CSV_NS" -o name 2>/dev/null \
              | sed 's|.*/||' | grep '^ibm-common-service-operator\.' | head -n1 || true)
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
      echo "Timed out waiting for the operator CSV. Check: kubectl get sub,installplan,csv -n $NS"
      exit 1
    EOT
  }
}

##############################################################################
# 4. CommonService CR "common-service"
#    The operator creates it; server-side apply sets only our fields on it
#    (license.accept, operatorNamespace, servicesNamespace, size). Until the
#    license is accepted the operator doesn't install ODLM.
#    Only when this module installed the operator: a reused one is left as is.
##############################################################################

resource "kubectl_manifest" "common_service" {
  count      = local.install_operator ? 1 : 0
  depends_on = [terraform_data.wait_for, null_resource.wait_for_csv]

  server_side_apply = true
  force_conflicts   = true

  yaml_body = yamlencode({
    apiVersion = "operator.ibm.com/v3"
    kind       = "CommonService"
    metadata = {
      name      = "common-service"
      namespace = var.namespace
    }
    spec = {
      license           = { accept = var.license_accept }
      operatorNamespace = var.namespace
      servicesNamespace = var.namespace
      size              = var.size
    }
  })
}

resource "null_resource" "wait_for_common_service" {
  depends_on = [terraform_data.wait_for, kubectl_manifest.common_service]

  triggers = {
    mode = local.install_operator ? "install" : "existing"
    spec = try(sha256(kubectl_manifest.common_service[0].yaml_body), "")
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
    }
    command = <<-EOT
      set -u
      echo "Waiting for CommonService common-service in $NS to reach Succeeded (ODLM gets installed first)..."
      for i in $(seq 1 ${var.common_service_wait_retries}); do
        PHASE=$(kubectl get commonservices.operator.ibm.com common-service -n "$NS" \
          -o jsonpath='{.status.phase}' 2>/dev/null || true)
        ODLM=$(kubectl get clusterserviceversions.operators.coreos.com -n "$NS" --no-headers \
          -o custom-columns=NAME:.metadata.name,PHASE:.status.phase 2>/dev/null \
          | awk '$1 ~ /^operand-deployment-lifecycle-manager\./ {print $1" "$2}' | head -n1 || true)
        echo "Attempt $i: CommonService phase = $${PHASE:-<none>}, ODLM = $${ODLM:-<pending>}"
        if [ "$PHASE" = "Succeeded" ]; then
          echo "Foundational services are ready."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out. Check: kubectl get commonservice common-service -n $NS -o yaml; kubectl get sub,installplan,csv -n $NS"
      exit 1
    EOT
  }
}

##############################################################################
# 5. Optional OperandRequest: asks ODLM to install foundational services
#    operands (e.g. ibm-im-operator for Identity Management / Keycloak).
#    Cloud Paks normally create their own; this is for standalone use.
##############################################################################

resource "kubectl_manifest" "operand_request" {
  count      = length(var.operands) > 0 ? 1 : 0
  depends_on = [terraform_data.wait_for, null_resource.wait_for_common_service]

  # On destroy, wait until ODLM has removed the operands (finalizer).
  wait = true

  yaml_body = yamlencode({
    apiVersion = "operator.ibm.com/v1alpha1"
    kind       = "OperandRequest"
    metadata = {
      name      = var.operand_request_name
      namespace = var.namespace
      labels    = local.owner_label
    }
    spec = {
      requests = [{
        registry          = "common-service"
        registryNamespace = var.namespace
        operands          = [for o in var.operands : { name = o }]
      }]
    }
  })
}

resource "null_resource" "wait_for_operands" {
  count      = length(var.operands) > 0 ? 1 : 0
  depends_on = [terraform_data.wait_for, kubectl_manifest.operand_request]

  triggers = {
    request = kubectl_manifest.operand_request[0].yaml_body
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
      NS         = var.namespace
    }
    command = <<-EOT
      set -u
      echo "Waiting for OperandRequest ${var.operand_request_name} to reach Running..."
      for i in $(seq 1 ${var.operand_wait_retries}); do
        PHASE=$(kubectl get operandrequests.operator.ibm.com ${var.operand_request_name} -n "$NS" \
          -o jsonpath='{.status.phase}' 2>/dev/null || true)
        echo "Attempt $i: OperandRequest phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Running" ]; then
          echo "Operands are running."
          exit 0
        fi
        sleep 30
      done
      echo "Timed out. Check: kubectl describe operandrequest ${var.operand_request_name} -n $NS"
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
