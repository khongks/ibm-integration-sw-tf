##############################################################################
# modules/subsystem: one API Connect subsystem CR
#   apply the CR -> wait for condition Ready=True -> read status.endpoints
#
# CRs use the 12.1.1 "simplified configuration": no microServiceSecurity,
# certManagerIssuer, issuer annotations, endpoint hosts or client DNs. The
# operator creates the issuers (apic-ingress-issuer / apic-self-signed-issuer),
# the certificates, the routes and the mTLS subject DNs itself.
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
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
}

locals {
  kubeconfig = pathexpand(var.kubeconfig_path)
  resource   = "${var.plural}.${split("/", var.api_version)[0]}"
}

resource "kubectl_manifest" "cr" {
  # On destroy, wait until the operator has removed its finalizer.
  wait = true

  yaml_body = yamlencode({
    apiVersion = var.api_version
    kind       = var.kind
    metadata = {
      name        = var.name
      namespace   = var.namespace
      annotations = var.annotations
    }
    spec = var.spec
  })
}

resource "null_resource" "wait" {
  triggers = {
    uid  = kubectl_manifest.cr.uid
    spec = sha256(kubectl_manifest.cr.yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      R="${local.resource}/${var.name}"
      echo "Waiting for ${var.kind} ${var.name} to become Ready..."
      for i in $(seq 1 ${var.wait_retries}); do
        READY=$(kubectl get "$R" -n ${var.namespace} -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
        STATE=$(kubectl get "$R" -n ${var.namespace} -o jsonpath='{.status.phase} {.status.state}' 2>/dev/null || true)
        echo "Attempt $i: Ready = $${READY:-<none>}, phase/state = $${STATE:-<none>}"
        [ "$READY" = "True" ] && exit 0
        sleep 30
      done
      echo "Timed out. Check: kubectl describe ${local.resource} ${var.name} -n ${var.namespace}"
      kubectl get "$R" -n ${var.namespace} -o jsonpath='{range .status.conditions[*]}{.type}={.status}: {.message}{"\n"}{end}' || true
      exit 1
    EOT
  }
}

data "kubernetes_resource" "cr" {
  depends_on = [null_resource.wait]

  api_version = var.api_version
  kind        = var.kind
  metadata {
    name      = var.name
    namespace = var.namespace
  }
}
