##############################################################################
# api-connect/nanogateway: DataPower Nano Gateway subsystem
#
#   0. Check           Gateway API CRDs, wildcard routes, existing operators
#   1-3. Operators     ../modules/operators (skipped if already installed)
#   4. Nano operator   ibm-nanogw-crds.yaml + ibm-nanogw.yaml   (skipped if installed)
#   5. Valkey          operator + TLS (cert-manager) + secret + standalone CR
#                      (skipped if you bring your own Redis 7+ with redis_hosts)
#   6. Nano Gateway    NanoGatewayCluster CR, wait for Ready
#
# Needs the API Connect 12.1.1.4 release_files.zip from IBM Fix Central,
# extracted; set release_files_dir to that folder.
# Docs: https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-datapower-nano-gateway-subsystem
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
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}



# Ordering hook for the root module (see var.upstream).
resource "terraform_data" "upstream" {
  input = var.upstream
}

locals {
  kubeconfig  = pathexpand(var.kubeconfig_path)
  files       = pathexpand(var.release_files_dir)
  owner       = "apic-nanogateway"
  owner_label = { "ibm-integration-tf/owner" = local.owner }

  license = merge(
    { accept = var.license_accept, license = var.license, use = var.license_use },
    var.license_metric == null ? {} : { metric = var.license_metric }
  )
}

##############################################################################
# 0. Check the cluster (one kubectl call at plan time)
##############################################################################

data "external" "cluster" {
  program = ["/bin/bash", "-c", <<-EOT
    set -u
    export KUBECONFIG="${local.kubeconfig}"
    dep() { kubectl get deployments -A --field-selector "metadata.name=$1" \
              -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {end}' 2>/dev/null | xargs; }
    owned() { kubectl get deployments -A --field-selector "metadata.name=$1" -l "ibm-integration-tf/owner=${local.owner}" -o name 2>/dev/null | head -n1; }
    GWAPI=$(kubectl get crd gateways.gateway.networking.k8s.io -o name 2>/dev/null)
    WILDCARD=$(kubectl get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.spec.routeAdmission.wildcardPolicy}' 2>/dev/null)
    DOMAIN=$(kubectl get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.status.domain}' 2>/dev/null)
    printf '{"gateway_api":"%s","wildcard":"%s","domain":"%s","nano":"%s","nano_owned":"%s","valkey":"%s","valkey_owned":"%s"}' \
      "$GWAPI" "$WILDCARD" "$DOMAIN" \
      "$(dep datapower-nano-operator)" "$(owned datapower-nano-operator)" \
      "$(dep valkey-operator)" "$(owned valkey-operator)"
  EOT
  ]
}

locals {
  c = data.external.cluster.result

  install_nano_operator = (
    var.nano_operator_install == "always" ? true :
    var.nano_operator_install == "never" ? false :
    local.c.nano == "" || local.c.nano_owned != ""
  )

  deploy_valkey = length(var.redis_hosts) == 0
  install_valkey_operator = local.deploy_valkey && (
    var.valkey_operator_install == "always" ? true :
    var.valkey_operator_install == "never" ? false :
    local.c.valkey == "" || local.c.valkey_owned != ""
  )

  gateway_domain = coalesce(var.gateway_domain, "nanogw.${local.c.domain}")
  redis_hosts    = local.deploy_valkey ? ["valkey.${var.namespace}.svc.cluster.local"] : var.redis_hosts

  # Placeholders used by the IBM release files.
  substitute = {
    "REPLACE-DOCKER-REGISTRY"   = var.nano_image_registry
    "DEFAULT_IMAGE_PULL_SECRET" = "ibm-entitlement-key"
  }
  needed_files = concat(
    local.install_nano_operator ? ["ibm-nanogw-crds.yaml", "ibm-nanogw.yaml"] : [],
    local.install_valkey_operator ? ["valkey-crds.yaml", "valkey-operator.yaml"] : [],
    local.deploy_valkey ? ["valkey_standalone_cr.yaml"] : [],
  )
}

resource "terraform_data" "preflight" {
  lifecycle {
    precondition {
      condition     = local.c.gateway_api != ""
      error_message = "Gateway API CRDs are missing (OCP < 4.19). Apply them first: oc apply -f <helper_files>/gateway-api-experimental-install-v1.4.1.yaml"
    }
    precondition {
      condition     = local.c.wildcard == "WildcardsAllowed" || var.enable_wildcard_routes
      error_message = "Wildcard routes are not allowed on the default IngressController. Set enable_wildcard_routes = true (cluster-wide change, needs cluster-admin approval) or patch it yourself: oc -n openshift-ingress-operator patch ingresscontroller/default --type=merge -p '{\"spec\":{\"routeAdmission\":{\"wildcardPolicy\":\"WildcardsAllowed\"}}}'"
    }
    precondition {
      condition     = alltrue([for f in local.needed_files : fileexists("${local.files}/${f}")])
      error_message = "Missing release files under ${local.files}: ${join(", ", [for f in local.needed_files : f if !fileexists("${local.files}/${f}")])}. Extract the API Connect 12.1.1.4 release_files.zip from Fix Central and set release_files_dir."
    }
    precondition {
      condition     = !local.install_nano_operator || length(trimspace(var.entitlement_key)) > 0
      error_message = "entitlement_key is required to create the pull secret in ${var.nano_operator_namespace} for the Nano Gateway operator. Set it with: export TF_VAR_entitlement_key=<key>"
    }
  }
}

##############################################################################
# 1-3. API Connect operators, namespace and pull secret
##############################################################################

module "operators" {
  source = "../operators"
  count  = var.operators_enabled ? 1 : 0

  kubeconfig_path  = var.kubeconfig_path
  namespace        = var.namespace
  owner            = local.owner
  entitlement_key  = var.entitlement_key
  create_namespace = var.create_namespace
  settings         = var.operators
}

# Cluster-wide change, so only done when explicitly asked for.
resource "null_resource" "wildcard_routes" {
  count = local.c.wildcard != "WildcardsAllowed" && var.enable_wildcard_routes ? 1 : 0

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = { KUBECONFIG = local.kubeconfig }
    command     = <<-EOT
      kubectl -n openshift-ingress-operator patch ingresscontroller/default --type=merge \
        -p '{"spec":{"routeAdmission":{"wildcardPolicy":"WildcardsAllowed"}}}'
    EOT
  }
}

##############################################################################
# 4. DataPower Nano Gateway operator (from release_files)
#    CRDs are applied server-side and never deleted on destroy: they're
#    cluster-wide and may be shared.
##############################################################################

resource "null_resource" "nano_crds" {
  count      = local.install_nano_operator ? 1 : 0
  depends_on = [terraform_data.preflight]

  triggers = { crds = filesha256("${local.files}/ibm-nanogw-crds.yaml") }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = { KUBECONFIG = local.kubeconfig }
    command     = "kubectl apply --server-side --force-conflicts -f '${local.files}/ibm-nanogw-crds.yaml'"
  }
}

locals {
  # Documents stay strings until they're in the map (decoded docs have mixed types).
  nano_yaml = local.install_nano_operator ? split("\n---", replace(replace(replace(replace(
    file("${local.files}/ibm-nanogw.yaml"),
    "REPLACE-DOCKER-REGISTRY", local.substitute["REPLACE-DOCKER-REGISTRY"]),
    "DEFAULT_IMAGE_PULL_SECRET", local.substitute["DEFAULT_IMAGE_PULL_SECRET"]),
    "namespace: datapower-nano-system", "namespace: ${var.nano_operator_namespace}"),
  "name: datapower-nano-system", "name: ${var.nano_operator_namespace}")) : []

  nano_by_kind = {
    for s in local.nano_yaml : "${yamldecode(s).kind}/${yamldecode(s).metadata.name}" => yamlencode(merge(yamldecode(s), {
      metadata = merge(yamldecode(s).metadata, { labels = merge(try(yamldecode(s).metadata.labels, {}), local.owner_label) })
    })) if try(yamldecode(s).kind, null) != null
  }
}

resource "kubectl_manifest" "nano_namespace" {
  for_each   = { for k, v in local.nano_by_kind : k => v if startswith(k, "Namespace/") }
  depends_on = [null_resource.nano_crds]
  yaml_body  = each.value
}

resource "kubectl_manifest" "nano_pull_secret" {
  count            = local.install_nano_operator ? 1 : 0
  depends_on       = [kubectl_manifest.nano_namespace]
  sensitive_fields = ["data"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "kubernetes.io/dockerconfigjson"
    metadata = {
      name      = "ibm-entitlement-key"
      namespace = var.nano_operator_namespace
      labels    = local.owner_label
    }
    data = {
      ".dockerconfigjson" = base64encode(jsonencode({
        auths = { "cp.icr.io" = {
          username = "cp"
          password = var.entitlement_key
          auth     = base64encode("cp:${var.entitlement_key}")
        } }
      }))
    }
  })
}

resource "kubectl_manifest" "nano_operator" {
  for_each         = { for k, v in local.nano_by_kind : k => v if !startswith(k, "Namespace/") }
  depends_on       = [kubectl_manifest.nano_pull_secret]
  yaml_body        = each.value
  wait_for_rollout = false
}

##############################################################################
# 5. Valkey (Redis-compatible store for the Nano Gateway)
##############################################################################

resource "null_resource" "valkey_crds" {
  count      = local.install_valkey_operator ? 1 : 0
  depends_on = [terraform_data.preflight]

  triggers = { crds = filesha256("${local.files}/valkey-crds.yaml") }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = { KUBECONFIG = local.kubeconfig }
    command     = "kubectl apply --server-side --force-conflicts -f '${local.files}/valkey-crds.yaml'"
  }
}

locals {
  release_subst = {
    for f in ["valkey-operator.yaml", "valkey_standalone_cr.yaml"] : f => (
      contains(local.needed_files, f) ? replace(replace(replace(
        file("${local.files}/${f}"),
        "REPLACE-DOCKER-REGISTRY", local.substitute["REPLACE-DOCKER-REGISTRY"]),
        "DEFAULT_IMAGE_PULL_SECRET", local.substitute["DEFAULT_IMAGE_PULL_SECRET"]),
      "namespace: default", "namespace: ${var.namespace}") : ""
    )
  }

  valkey_operator_docs = local.install_valkey_operator ? {
    for d in [for s in split("\n---", local.release_subst["valkey-operator.yaml"]) : try(yamldecode(s), null)] :
    "${d.kind}/${d.metadata.name}" => yamlencode(merge(d, {
      metadata = merge(d.metadata, { labels = merge(try(d.metadata.labels, {}), local.owner_label) })
    })) if try(d.kind, null) != null
  } : {}

  valkey_cr = local.deploy_valkey ? one([
    for s in split("\n---", local.release_subst["valkey_standalone_cr.yaml"]) : yamldecode(s)
    if try(yamldecode(s).kind, null) == "Valkey"
  ]) : null
}

resource "kubectl_manifest" "valkey_operator" {
  for_each          = local.valkey_operator_docs
  depends_on        = [null_resource.valkey_crds, module.operators, terraform_data.upstream]
  yaml_body         = each.value
  server_side_apply = true
  force_conflicts   = true
  wait_for_rollout  = false
}

# "Grant the restricted SCC to the default service account in your namespace".
resource "kubectl_manifest" "valkey_scc" {
  count      = local.deploy_valkey ? 1 : 0
  depends_on = [module.operators, terraform_data.upstream]

  yaml_body = yamlencode({
    apiVersion = "rbac.authorization.k8s.io/v1"
    kind       = "RoleBinding"
    metadata   = { name = "valkey-default-restricted-scc", namespace = var.namespace }
    roleRef = {
      apiGroup = "rbac.authorization.k8s.io"
      kind     = "ClusterRole"
      name     = "system:openshift:scc:restricted"
    }
    subjects = [{ kind = "ServiceAccount", name = "default", namespace = var.namespace }]
  })
}

resource "random_password" "valkey" {
  length  = 24
  special = false
}

resource "kubectl_manifest" "valkey_secret" {
  count            = local.deploy_valkey ? 1 : 0
  depends_on       = [module.operators, terraform_data.upstream]
  sensitive_fields = ["stringData"]

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Secret"
    type       = "Opaque"
    metadata   = { name = var.redis_credential_secret, namespace = var.namespace }
    stringData = { username = "default", password = random_password.valkey.result }
  })
}

# TLS for Valkey, issued by cert-manager instead of setup-valkey-self-signed-tls.sh.
# The secret gets ca.crt, tls.crt and tls.key, as the Valkey CR expects.
resource "kubectl_manifest" "valkey_tls" {
  for_each = !local.deploy_valkey ? {} : { for k, v in {
    "1-selfsigned" = {
      apiVersion = "cert-manager.io/v1", kind = "Issuer"
      metadata   = { name = "valkey-selfsigned", namespace = var.namespace }
      spec       = { selfSigned = {} }
    }
    "2-ca" = {
      apiVersion = "cert-manager.io/v1", kind = "Certificate"
      metadata   = { name = "valkey-ca", namespace = var.namespace }
      spec = {
        isCA       = true
        commonName = "ValkeyCA"
        secretName = "valkey-ca"
        duration   = "87600h"
        issuerRef  = { name = "valkey-selfsigned", kind = "Issuer" }
      }
    }
    "3-ca-issuer" = {
      apiVersion = "cert-manager.io/v1", kind = "Issuer"
      metadata   = { name = "valkey-ca-issuer", namespace = var.namespace }
      spec       = { ca = { secretName = "valkey-ca" } }
    }
    "4-server" = {
      apiVersion = "cert-manager.io/v1", kind = "Certificate"
      metadata   = { name = var.redis_tls_secret, namespace = var.namespace }
      spec = {
        secretName = var.redis_tls_secret
        commonName = "valkey.${var.namespace}.svc.cluster.local"
        duration   = "17520h"
        dnsNames = flatten([for n in ["valkey", "valkey-headless", "valkey-leader", "valkey-leader-headless"] : [
          n, "${n}.${var.namespace}.svc", "${n}.${var.namespace}.svc.cluster.local"
        ]])
        issuerRef = { name = "valkey-ca-issuer", kind = "Issuer" }
      }
    }
  } : k => yamlencode(v) }

  depends_on = [module.operators, terraform_data.upstream]
  yaml_body  = each.value
}

resource "kubectl_manifest" "valkey" {
  count = local.deploy_valkey ? 1 : 0
  depends_on = [
    kubectl_manifest.valkey_operator,
    kubectl_manifest.valkey_scc,
    kubectl_manifest.valkey_secret,
    kubectl_manifest.valkey_tls,
  ]

  yaml_body = yamlencode(merge(local.valkey_cr, {
    metadata = {
      name      = local.valkey_cr.metadata.name
      namespace = var.namespace
      labels    = merge(try(local.valkey_cr.metadata.labels, {}), local.owner_label)
    }
    spec = merge(local.valkey_cr.spec, {
      kubernetesConfig = merge(local.valkey_cr.spec.kubernetesConfig, {
        valkeySecret                         = { name = var.redis_credential_secret, key = "password" }
        persistentVolumeClaimRetentionPolicy = { whenDeleted = "Retain", whenScaled = "Retain" }
      })
      TLS = merge(local.valkey_cr.spec.TLS, { secret = { secretName = var.redis_tls_secret } })
      }, var.valkey_storage_size == null ? {} : {
      storage = { volumeClaimTemplate = { spec = merge(
        { accessModes = ["ReadWriteOnce"], resources = { requests = { storage = var.valkey_storage_size } } },
        var.storage_class == null ? {} : { storageClassName = var.storage_class }
      ) } }
    })
  }))
}

resource "null_resource" "wait_for_valkey" {
  count      = local.deploy_valkey ? 1 : 0
  depends_on = [kubectl_manifest.valkey]

  triggers = { spec = sha256(kubectl_manifest.valkey[0].yaml_body) }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = { KUBECONFIG = local.kubeconfig }
    command     = <<-EOT
      set -u
      for i in $(seq 1 40); do
        READY=$(kubectl get pod valkey-0 -n ${var.namespace} -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null || true)
        echo "Attempt $i: valkey-0 ready = $${READY:-<none>}"
        [ "$READY" = "true" ] && exit 0
        sleep 15
      done
      echo "Timed out. Check: kubectl get valkey,pods -n ${var.namespace}; kubectl logs -n ${var.namespace} deploy/valkey-operator"
      exit 1
    EOT
  }
}

resource "null_resource" "wait_for_nano_operator" {
  depends_on = [kubectl_manifest.nano_operator]

  triggers = { mode = local.install_nano_operator ? "install" : "existing" }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = { KUBECONFIG = local.kubeconfig }
    command     = <<-EOT
      set -u
      for i in $(seq 1 40); do
        AVAIL=$(kubectl get deployments -A --field-selector metadata.name=datapower-nano-operator \
          -o jsonpath='{.items[0].status.availableReplicas}' 2>/dev/null || true)
        echo "Attempt $i: datapower-nano-operator available = $${AVAIL:-0}"
        [ "$${AVAIL:-0}" -ge 1 ] 2>/dev/null && exit 0
        sleep 15
      done
      echo "Timed out. Check: kubectl get pods -A -l app.kubernetes.io/name=datapower-nano-operator"
      exit 1
    EOT
  }
}

##############################################################################
# 6. NanoGatewayCluster CR
##############################################################################

module "nanogateway" {
  source = "../subsystem"
  depends_on = [
    terraform_data.preflight,
    module.operators, terraform_data.upstream,
    null_resource.wildcard_routes,
    null_resource.wait_for_nano_operator,
    null_resource.wait_for_valkey,
  ]

  kubeconfig_path = var.kubeconfig_path
  namespace       = var.namespace
  api_version     = "nanogateway.apiconnect.ibm.com/v1beta1"
  kind            = "NanoGatewayCluster"
  plural          = "nanogatewayclusters"
  name            = var.instance_name
  annotations     = { "apiconnect-operator/cp4i" = tostring(var.cp4i) }
  wait_retries    = var.wait_retries

  spec = merge(
    {
      version          = var.apic_version
      profile          = var.profile
      license          = local.license
      imagePullSecrets = ["ibm-entitlement-key"]
      imageRegistry    = var.image_registry
      gatewayDomain    = local.gateway_domain
      redis = {
        hosts      = local.redis_hosts
        port       = var.redis_port
        mode       = "standalone"
        credential = { secretName = var.redis_credential_secret }
        tls        = { secretName = var.redis_tls_secret }
      }
    },
    var.spec_overrides,
  )
}
