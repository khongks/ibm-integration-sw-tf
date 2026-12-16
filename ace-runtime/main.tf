##############################################################################
# ace-runtime: deploy ACE applications from Git repos, one IntegrationRuntime
# each (var.runtimes, keyed by runtime name)
#
#   1. Build the BAR     local: git clone + ibmint/mqsicreatebar (local ACE install)
#   2. Upload the BAR    local: curl PUT <dashboard-api>/api/v1/bar-files/<name>
#   3. Run it            IntegrationRuntime spec.barURL ──▶ Dashboard content server
#
# Needs: ../ace-dashboard applied (App Connect operator and a Ready Dashboard
# with spec.api.enabled = true and persistent storage), plus a local ACE
# install (ibmint) and git + curl on the machine running Terraform.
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
  kubeconfig          = pathexpand(var.kubeconfig_path)
  dashboard_namespace = coalesce(var.dashboard_namespace, var.namespace)
  ace_dir             = pathexpand(var.ace_install_dir)

  # Each runtime's settings: its var.runtimes entry, else the module-level variable.
  rt = {
    for name, r in var.runtimes : name => {
      git_url         = coalesce(r.git_url, var.git_url)
      git_ref         = coalesce(r.git_ref, var.git_ref)
      git_commit_pin  = r.git_commit != null ? r.git_commit : var.git_commit
      git_context_dir = r.git_context_dir != null ? r.git_context_dir : var.git_context_dir
      project_name    = coalesce(r.project_name, var.project_name)
      bar_builder     = coalesce(r.bar_builder, var.bar_builder)
      ace_version     = coalesce(r.ace_version, var.ace_version)
      license         = coalesce(r.license, var.license)
      license_use     = coalesce(r.license_use, var.license_use)
      replicas        = coalesce(r.replicas, var.replicas)
      cpu_request     = coalesce(r.cpu_request, var.cpu_request)
      cpu_limit       = coalesce(r.cpu_limit, var.cpu_limit)
      memory_request  = coalesce(r.memory_request, var.memory_request)
      memory_limit    = coalesce(r.memory_limit, var.memory_limit)
      e2em            = r.enable_e2e_monitoring != null ? r.enable_e2e_monitoring : var.enable_e2e_monitoring
      span_processor  = coalesce(r.e2e_span_processor, var.e2e_span_processor)
      configurations  = r.configurations != null ? r.configurations : []
      # owner/repo for GitHub URLs, used to look up the branch head commit.
      github_match = try(regex("^https://github\\.com/([^/]+)/([^/]+?)(?:\\.git)?/?$", coalesce(r.git_url, var.git_url)), null)
    }
  }
}

##############################################################################
# Inputs: the commit to build for each runtime, and the Dashboard
##############################################################################

# Commit to build: the head of git_ref (GitHub), or git_commit if set.
data "http" "git_head" {
  for_each = { for name, r in local.rt : name => r if r.git_commit_pin == null }

  url = "https://api.github.com/repos/${try(each.value.github_match[0], "")}/${try(each.value.github_match[1], "")}/commits/${each.value.git_ref}"
  request_headers = {
    Accept     = "application/vnd.github.sha"
    User-Agent = "terraform-ace-runtime"
  }

  lifecycle {
    precondition {
      condition     = each.value.github_match != null
      error_message = "Runtime ${each.key}: git_url ${each.value.git_url} is not a github.com repo, so the branch head can't be looked up. Set git_commit."
    }
    postcondition {
      condition     = self.status_code == 200
      error_message = "Runtime ${each.key}: GitHub lookup of ${each.value.git_url} @ ${each.value.git_ref} failed (HTTP ${self.status_code}). Check git_url/git_ref, or set git_commit."
    }
  }
}

# Read after var.wait_for: in the root module the Dashboard (and its CRD) is
# created in the same apply, so this read is deferred until the Dashboard is
# Ready. The preconditions on null_resource.bar then run at apply time.
data "kubernetes_resource" "dashboard" {
  depends_on = [terraform_data.wait_for]

  api_version = "appconnect.ibm.com/v1beta1"
  kind        = "Dashboard"
  metadata {
    name      = var.dashboard_name
    namespace = local.dashboard_namespace
  }
}

locals {
  dashboard_status   = try(data.kubernetes_resource.dashboard.object.status, {})
  dashboard_api_url  = trimsuffix(coalesce(var.dashboard_api_url, try(local.dashboard_status.adminApiUrl, null), "UNRESOLVED"), "/")
  dashboard_storage  = try(data.kubernetes_resource.dashboard.object.spec.storage.type, "unknown")
  dashboard_api_on   = try(data.kubernetes_resource.dashboard.object.spec.api.enabled, true)
  dashboard_is_ready = try(local.dashboard_status.phase, "") == "Ready"

  # With Keycloak on (always the case on a cluster with Platform UI), the
  # Dashboard API needs a bearer token: scripts/dashboard-token.sh gets one at
  # apply time from /api/v1/tokens with dashboard_api_username/password or the
  # credentials Secret.
  dashboard_keycloak = tostring(try(data.kubernetes_resource.dashboard.object.spec.authentication.integrationKeycloak.enabled, false))
  token_script       = "${path.module}/scripts/dashboard-token.sh"
  token_env = {
    KUBECONFIG            = local.kubeconfig
    DASHBOARD_API         = local.dashboard_api_url
    CURL_INSECURE         = var.dashboard_api_insecure ? "-k" : ""
    DASH_KEYCLOAK         = local.dashboard_keycloak
    DASH_USER             = var.dashboard_api_username != null ? var.dashboard_api_username : ""
    DASH_SECRET_NAMESPACE = try(var.dashboard_api_credentials_secret.namespace, "")
    DASH_SECRET_NAME      = try(var.dashboard_api_credentials_secret.name, "")
  }
  # Kept out of plan output and state; the scripts never print it.
  dashboard_api_password = nonsensitive(var.dashboard_api_password != null ? var.dashboard_api_password : "")

  # One BAR per commit and runtime, e.g. FlightDetails-1648b261d983-7393f9. A
  # new commit uploads a new BAR and the IntegrationRuntime rolls to it. Old
  # BARs stay in the Dashboard so you can roll back by pinning git_commit.
  # The suffix is a hash of the build settings, so changing how the BAR is
  # built (for example ibmint -> mqsicreatebar) produces a new BAR instead of
  # reusing an old one with the same commit.
  bar = {
    for name, r in local.rt : name => {
      git_commit = r.git_commit_pin != null ? r.git_commit_pin : trimspace(data.http.git_head[name].response_body)
      build_id   = substr(sha256(join(",", [r.bar_builder, r.git_context_dir, r.project_name])), 0, 6)
    }
  }
  bar_name  = { for name, r in local.rt : name => "${r.project_name}-${substr(local.bar[name].git_commit, 0, 12)}-${local.bar[name].build_id}" }
  build_dir = { for name, b in local.bar_name : name => "${abspath(path.module)}/.build/${b}" }
}

##############################################################################
# 1 + 2. Build each BAR locally and upload it to the Dashboard
##############################################################################

resource "null_resource" "bar" {
  for_each   = local.rt
  depends_on = [terraform_data.wait_for]

  # Only what defines the BAR: the Dashboard URL is read at apply time, so a
  # change elsewhere (which defers that read) doesn't rebuild every BAR.
  triggers = {
    bar_name        = local.bar_name[each.key]
    git_url         = each.value.git_url
    git_commit      = local.bar[each.key].git_commit
    git_context_dir = each.value.git_context_dir
    project_name    = each.value.project_name
    bar_builder     = each.value.bar_builder
  }

  lifecycle {
    precondition {
      condition     = local.dashboard_is_ready
      error_message = "Dashboard ${local.dashboard_namespace}/${var.dashboard_name} is not Ready. Apply ../ace-dashboard first."
    }
    precondition {
      condition     = local.dashboard_api_on && local.dashboard_storage != "none"
      error_message = "Dashboard ${var.dashboard_name} can't store BAR files: it needs spec.api.enabled = true and a storage type other than 'none' (it has '${local.dashboard_storage}')."
    }
    precondition {
      condition = (each.value.bar_builder == "mqsicreatebar"
        ? fileexists("${local.ace_dir}/tools/mqsicreatebar")
      : fileexists("${local.ace_dir}/server/bin/mqsiprofile"))
      error_message = "Runtime ${each.key}: no ACE ${each.value.bar_builder == "mqsicreatebar" ? "Toolkit (tools/mqsicreatebar)" : "runtime (server/bin/mqsiprofile)"} found under ${local.ace_dir}. Set ace_install_dir."
    }
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = merge(local.token_env, {
      DASH_PASSWORD = local.dashboard_api_password
      TOKEN_SCRIPT  = local.token_script
      BUILD_DIR     = local.build_dir[each.key]
      ACE_DIR       = local.ace_dir
    })
    command = <<-EOT
      set -euo pipefail
      BAR="${local.bar_name[each.key]}.bar"

      # Bearer token when the Dashboard uses Keycloak (empty otherwise).
      TOKEN=$(/bin/bash "$TOKEN_SCRIPT")
      if [ -n "$TOKEN" ]; then AUTH_H="Authorization: Bearer $TOKEN"; else AUTH_H="X-Dashboard-Auth: none"; fi

      # Skip the build and upload if this exact BAR is already in the Dashboard.
      if curl -sS $CURL_INSECURE --fail "$DASHBOARD_API/api/v1/bar-files" -H 'Accept: application/json' -H "$AUTH_H" \
           | grep -q "\"$BAR\""; then
        echo "$BAR is already in the Dashboard, skipping build and upload."
        exit 0
      fi

      echo "==> 1. Building $BAR from ${each.value.git_url} @ ${local.bar[each.key].git_commit}"
      rm -rf -- "$BUILD_DIR"
      mkdir -p "$BUILD_DIR/ws"
      git clone --quiet "${each.value.git_url}" "$BUILD_DIR/repo"
      git -C "$BUILD_DIR/repo" checkout --quiet "${local.bar[each.key].git_commit}"
      # ibmint wants a workspace dir that contains the project dir.
      cp -R "$BUILD_DIR/repo/${each.value.git_context_dir}" "$BUILD_DIR/ws/${each.value.project_name}"

      PROJ_DIR="$BUILD_DIR/ws/${each.value.project_name}"

      if [ "${each.value.bar_builder}" = "mqsicreatebar" ]; then
        # Toolkit headless build: runs the project builders (restApiBuilder etc.),
        # so generated sources such as gen/<Project>.msgflow for REST APIs are
        # created and compiled into the BAR.
        "$ACE_DIR/tools/mqsicreatebar" \
          -data "$BUILD_DIR/ws" \
          -b "$BUILD_DIR/$BAR" \
          -a "${each.value.project_name}" \
          -cleanBuild
      else
        # Runtime-only packaging: no Toolkit builders, so nothing is generated.
        (
          set +u   # mqsiprofile refers to unset variables
          source "$ACE_DIR/server/bin/mqsiprofile" >/dev/null
          ibmint package \
            --input-path "$BUILD_DIR/ws" \
            --project "${each.value.project_name}" \
            --output-bar-file "$BUILD_DIR/$BAR"
        )
      fi

      # Guard: the REST API main flow named in restapi.descriptor must now exist.
      # Otherwise the runtime fails with BIP6307E "implementing message flow
      # 'gen.<Project>' could not be found".
      if [ -f "$PROJ_DIR/restapi.descriptor" ]; then
        IMPL=$(grep -o 'implementation="[^"]*\.msgflow"' "$PROJ_DIR/restapi.descriptor" | head -1 | cut -d'"' -f2)
        if [ -n "$IMPL" ] && [ ! -f "$PROJ_DIR/$IMPL" ]; then
          echo "ERROR: REST API main flow '$IMPL' was not generated. Use bar_builder = \"mqsicreatebar\" (Toolkit)," >&2
          echo "       or commit '$IMPL' to the repo if you use bar_builder = \"ibmint\"." >&2
          exit 1
        fi
      fi
      [ -s "$BUILD_DIR/$BAR" ] || { echo "ERROR: $BAR was not created." >&2; exit 1; }
      ls -la "$BUILD_DIR/$BAR"

      echo "==> 2. Uploading $BAR to $DASHBOARD_API"
      curl -sS $CURL_INSECURE --fail -X PUT "$DASHBOARD_API/api/v1/bar-files/${local.bar_name[each.key]}" \
        -H 'Accept: application/json' \
        -H 'Content-Type: application/octet-stream' \
        -H "$AUTH_H" \
        --data-binary "@$BUILD_DIR/$BAR"
      echo
      echo "Upload complete."
    EOT
  }
}

# Look up the content-server URL of each uploaded BAR in the Dashboard API.
# Token for the lookup below (empty when the Dashboard doesn't use Keycloak).
data "external" "dashboard_token" {
  depends_on = [null_resource.bar]

  program = concat(
    ["env"],
    [for k, v in merge(local.token_env, { DASH_PASSWORD = var.dashboard_api_password != null ? var.dashboard_api_password : "" }) : "${k}=${v}"],
    ["/bin/bash", local.token_script, "--json"],
  )
}

data "http" "bar_files" {
  depends_on = [null_resource.bar]

  url      = "${local.dashboard_api_url}/api/v1/bar-files"
  insecure = var.dashboard_api_insecure
  # sensitive(): keeps the Dashboard bearer token out of plan output.
  request_headers = sensitive(merge(
    { Accept = "application/json" },
    data.external.dashboard_token.result.token != "" ? { Authorization = "Bearer ${data.external.dashboard_token.result.token}" } : {},
  ))

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "GET ${local.dashboard_api_url}/api/v1/bar-files returned HTTP ${self.status_code}."
    }
  }
}

locals {
  bar_files = try(jsondecode(data.http.bar_files.response_body).barFiles, [])
  bar_url = {
    for name, b in local.bar_name : name => try([
      for f in local.bar_files : f.url if trimsuffix(f.name, ".bar") == b
    ][0], null)
  }
}

##############################################################################
# 2b. Cluster inputs, read at plan time (after var.wait_for):
#     - spec.configurations of every IntegrationRuntime in the namespace: the
#       App Connect operator adds its own (e.g. <app>-mcp-ba-creds,
#       <app>-ir-adminssl), and the list is replaced as a whole, so they are
#       kept next to the ones set here
#     - with any runtime tracing: the e2e endpoint, plus sha256 hashes (never
#       the values) of the token and CA, so a new token or CA rebuilds the
#       tracing Configurations
##############################################################################

locals {
  e2em_rt = { for name, r in local.rt : name => r if r.e2em }
  e2em    = length(local.e2em_rt) > 0

  e2em_config_names = {
    for name, r in local.rt : name => r.e2em ? [
      "${name}-e2em-vault",
      "${name}-e2em-vaultkey",
      "${name}-e2em-ca",
      "${name}-e2em-serverconf",
    ] : []
  }
  e2em_env = {
    KUBECONFIG   = local.kubeconfig
    NS           = var.namespace
    MON_NS       = var.e2e_monitoring_namespace
    MON_NAME     = var.e2e_monitoring_instance
    ENDPOINT     = var.e2e_otel_endpoint != null ? var.e2e_otel_endpoint : ""
    TOKEN_SECRET = var.e2e_token_secret
    CA_CONFIGMAP = var.e2e_ca_configmap
    E2EM         = local.e2em ? "1" : ""
  }
}

data "external" "cluster" {
  depends_on = [terraform_data.wait_for]

  program = concat(["env"], [for k, v in local.e2em_env : "${k}=${v}"], ["/bin/bash", "-c", <<-EOT
    set -u
    # name=cfg1 cfg2;name2=...;
    CFG=$(kubectl get integrationruntimes.appconnect.ibm.com -n "$NS" \
      -o jsonpath='{range .items[*]}{.metadata.name}={.spec.configurations[*]};{end}' 2>/dev/null || true)
    EP="" TOK="" CA=""
    if [ -n "$E2EM" ]; then
      EP="$ENDPOINT"
      if [ -z "$EP" ]; then
        EP=$(kubectl get monitorings.integration.ibm.com "$MON_NAME" -n "$MON_NS" \
          -o jsonpath='{.status.endpoints[?(@.name=="grpcs")].uri}' 2>/dev/null || true)
      fi
      TOK=$(kubectl get secret "$TOKEN_SECRET" -n "$NS" -o jsonpath='{.data.token}' 2>/dev/null || true)
      CA=$(kubectl get configmap "$CA_CONFIGMAP" -n "$NS" -o jsonpath='{.data.service-ca\.crt}' 2>/dev/null || true)
    fi
    h() { if [ -n "$1" ]; then printf '%s' "$1" | shasum -a 256 | cut -c1-16; fi; }
    printf '{"endpoint":"%s","token_sha":"%s","ca_sha":"%s","configurations":"%s"}' "$EP" "$(h "$TOK")" "$(h "$CA")" "$CFG"
  EOT
  ])
}

locals {
  e2em_endpoint = try(data.external.cluster.result.endpoint, "")

  live_configurations = {
    for item in compact(split(";", try(data.external.cluster.result.configurations, ""))) :
    split("=", item)[0] => compact(split(" ", try(split("=", item)[1], "")))
  }
  # spec.configurations of each runtime: tracing, then the entry's own list,
  # then whatever else is on the live runtime (added by the operator). The
  # tracing ones of a runtime that no longer traces are dropped.
  configurations = {
    for name, r in local.rt : name => distinct(concat(
      local.e2em_config_names[name],
      r.configurations,
      [for c in try(local.live_configurations[name], []) : c if !startswith(c, "${name}-e2em-")],
    ))
  }
  # Set spec.configurations only when this module has something in it (or must
  # remove tracing from it); otherwise leave the field to the operator.
  set_configurations = {
    for name, r in local.rt : name => (
      length(local.e2em_config_names[name]) + length(r.configurations) > 0 ||
      length([for c in try(local.live_configurations[name], []) : c if startswith(c, "${name}-e2em-")]) > 0
    )
  }
}

##############################################################################
# 2c. End-to-end monitoring (runtimes with enable_e2e_monitoring):
#     OpenTelemetry tracing Configurations, per runtime.
#     Docs: "Configuring App Connect runtime tracing for end-to-end monitoring".
#       <app>-e2em-vault       vaultarchive     ACE vault with the opentelemetry
#                                               credential "e2em" (accessToken =
#                                               the e2em service-account token)
#       <app>-e2em-vaultkey    vaultarchivekey  key of that archive (random)
#       <app>-e2em-ca          generic          e2em-ca.crt -> /home/aceuser/generic
#       <app>-e2em-serverconf  serverconf       OpenTelemetryManager settings
#     Built at apply time by a local script and applied with kubectl, so the
#     token and keys stay out of Terraform state. The script records a hash of
#     its inputs on <app>-e2em-serverconf and does nothing (no rebuild, no
#     restart) when they haven't changed.
##############################################################################

resource "null_resource" "e2em_config" {
  for_each   = local.e2em_rt
  depends_on = [terraform_data.wait_for]

  triggers = {
    kubeconfig     = local.kubeconfig
    namespace      = var.namespace
    names          = join(",", local.e2em_config_names[each.key])
    endpoint       = local.e2em_endpoint
    token_sha      = data.external.cluster.result.token_sha
    ca_sha         = data.external.cluster.result.ca_sha
    span_processor = each.value.span_processor
    ace_dir        = local.ace_dir
  }

  lifecycle {
    precondition {
      condition     = local.e2em_endpoint != ""
      error_message = "No end-to-end monitoring endpoint: Monitoring ${var.e2e_monitoring_namespace}/${var.e2e_monitoring_instance} has no grpcs endpoint in its status. Install ../e2e-monitoring first, or set e2e_otel_endpoint."
    }
    precondition {
      condition     = data.external.cluster.result.token_sha != ""
      error_message = "Secret ${var.namespace}/${var.e2e_token_secret} (the e2em trace-client token) is missing or empty. Add \"${var.namespace}\" to ../e2e-monitoring trace_clients and apply it first."
    }
    precondition {
      condition     = data.external.cluster.result.ca_sha != ""
      error_message = "ConfigMap ${var.namespace}/${var.e2e_ca_configmap} has no service-ca.crt key. Set e2e_ca_configmap."
    }
    precondition {
      condition     = fileexists("${local.ace_dir}/server/bin/mqsiprofile")
      error_message = "No ACE runtime (server/bin/mqsiprofile) under ${local.ace_dir}: ibmint is needed to build the e2e monitoring vault. Set ace_install_dir."
    }
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = merge(local.e2em_env, {
      ENDPOINT       = local.e2em_endpoint
      ACE_DIR        = local.ace_dir
      APP            = each.key
      SPAN_PROCESSOR = each.value.span_processor
    })
    command = <<-EOT
      set -euo pipefail
      umask 077
      WORK=$(mktemp -d)
      trap 'rm -rf -- "$WORK"' EXIT

      TOKEN=$(kubectl get secret "$TOKEN_SECRET" -n "$NS" -o jsonpath='{.data.token}' | base64 -d)
      [ -n "$TOKEN" ] || { echo "ERROR: Secret $NS/$TOKEN_SECRET has no token." >&2; exit 1; }
      kubectl get configmap "$CA_CONFIGMAP" -n "$NS" -o jsonpath='{.data.service-ca\.crt}' > "$WORK/e2em-ca.crt"
      [ -s "$WORK/e2em-ca.crt" ] || { echo "ERROR: ConfigMap $NS/$CA_CONFIGMAP has no service-ca.crt." >&2; exit 1; }

      # Same inputs as the Configurations on the cluster: nothing to do.
      INPUTS_SHA=$( { printf '%s\n%s\n%s\n' "$ENDPOINT" "$SPAN_PROCESSOR" "$TOKEN"; cat "$WORK/e2em-ca.crt"; } | shasum -a 256 | cut -c1-32)
      HAVE=$(kubectl get configurations.appconnect.ibm.com "$APP-e2em-serverconf" -n "$NS" \
        -o jsonpath='{.metadata.annotations.ibm-integration-tf/e2em-inputs-sha}' 2>/dev/null || true)
      ALL=1
      for n in vault vaultkey ca serverconf; do
        kubectl get configurations.appconnect.ibm.com "$APP-e2em-$n" -n "$NS" >/dev/null 2>&1 || ALL=0
      done
      if [ "$ALL" = 1 ] && [ "$HAVE" = "$INPUTS_SHA" ]; then
        echo "e2e monitoring: tracing Configurations for $APP are up to date."
        exit 0
      fi

      echo "==> e2e monitoring: building tracing Configurations for $APP (endpoint $ENDPOINT)"
      VAULT_KEY=$(openssl rand -hex 24)
      ARCHIVE_KEY=$(openssl rand -hex 24)
      (
        set +u   # mqsiprofile refers to unset variables
        source "$ACE_DIR/server/bin/mqsiprofile" >/dev/null
        ibmint create vault "$WORK/vault" --external-directory-vault-key "$VAULT_KEY" >/dev/null
        ibmint set credential --external-directory-vault "$WORK/vault" --external-directory-vault-key "$VAULT_KEY" \
          --credential-type opentelemetry --credential-name e2em \
          --auth-type accessToken --access-token "$TOKEN" >/dev/null
        ibmint export credentials --archive-location "$WORK/vault.zip" --archive-key "$ARCHIVE_KEY" \
          --external-directory-vault "$WORK/vault" --external-directory-vault-key "$VAULT_KEY" >/dev/null
      )
      [ -s "$WORK/vault.zip" ] || { echo "ERROR: ibmint did not create the vault archive." >&2; exit 1; }
      (cd "$WORK" && zip -q ca.zip e2em-ca.crt)

      cat > "$WORK/server.conf.yaml" <<YAML
      serverConfVersion: 1
      ResourceManagers:
        OpenTelemetryManager:
          openTelemetryEnabled: true
          exporterOtlpGrpcEndpoint: '$ENDPOINT'
          openTelemetryTruststoreType: 'PEM'
          openTelemetryTruststoreFile: '/home/aceuser/generic/e2em-ca.crt'
          openTelemetryGrpcSecurityId: 'e2em'
          openTelemetrySpanProcessor: '$SPAN_PROCESSOR'
      YAML

      b64() { base64 < "$1" | tr -d '\n'; }
      cfg() {  # name type base64-data description
        printf 'apiVersion: appconnect.ibm.com/v1beta1\nkind: Configuration\nmetadata:\n  name: %s\n  namespace: %s\n  labels:\n    app: %s\n    ibm-integration-tf/owner: ace-runtime\n  annotations:\n    ibm-integration-tf/e2em-inputs-sha: "%s"\nspec:\n  type: %s\n  description: %s\n  data: %s\n---\n' \
          "$1" "$NS" "$APP" "$INPUTS_SHA" "$2" "$4" "$3"
      }
      {
        cfg "$APP-e2em-vault"      vaultarchive    "$(b64 "$WORK/vault.zip")"        "'e2e monitoring: vault with the opentelemetry credential e2em'"
        cfg "$APP-e2em-vaultkey"   vaultarchivekey "$(printf '%s' "$ARCHIVE_KEY" | base64 | tr -d '\n')" "'e2e monitoring: vault archive key'"
        cfg "$APP-e2em-ca"         generic         "$(b64 "$WORK/ca.zip")"           "'e2e monitoring: collector CA (e2em-ca.crt)'"
        # serverconf last: its annotation marks the set as complete.
        cfg "$APP-e2em-serverconf" serverconf      "$(b64 "$WORK/server.conf.yaml")" "'e2e monitoring: OpenTelemetry settings'"
      } > "$WORK/configs.yaml"
      kubectl apply -f "$WORK/configs.yaml"

      # A rebuild (new token, CA or endpoint) for a runtime that already uses
      # these Configurations: restart it so it reloads the vault. On first
      # enable the IntegrationRuntime spec change rolls it anyway.
      if kubectl get integrationruntimes.appconnect.ibm.com "$APP" -n "$NS" -o jsonpath='{.spec.configurations}' 2>/dev/null \
           | grep -q "\"$APP-e2em-vault\""; then
        echo "Restarting $APP to load the new tracing configuration."
        kubectl rollout restart "deployment/$APP-ir" -n "$NS"
      fi
    EOT
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = self.triggers.kubeconfig
    }
    # Also runs when this resource is replaced. The runtime still uses the
    # Configurations then, and the App Connect webhook refuses to delete them;
    # keep them, since the create step checks and overwrites them. On a full
    # destroy the IntegrationRuntime is deleted first, so they go.
    command = <<-EOT
      for n in $(echo "${self.triggers.names}" | tr ',' ' '); do
        if ! OUT=$(kubectl delete configurations.appconnect.ibm.com "$n" -n "${self.triggers.namespace}" --ignore-not-found 2>&1); then
          if echo "$OUT" | grep -q "being used by"; then
            echo "Keeping Configuration $n: still used by an IntegrationRuntime."
          else
            echo "$OUT" >&2
            exit 1
          fi
        else
          echo "$OUT"
        fi
      done
    EOT
  }
}

##############################################################################
# 3. One IntegrationRuntime per runtime, pointing at its uploaded BAR
##############################################################################

resource "kubectl_manifest" "integration_runtime" {
  for_each   = local.rt
  depends_on = [terraform_data.wait_for, null_resource.e2em_config]
  # On destroy, wait for the operator to clean up.
  wait = true

  yaml_body = yamlencode({
    apiVersion = "appconnect.ibm.com/v1beta1"
    kind       = "IntegrationRuntime"
    metadata = {
      name      = each.key
      namespace = var.namespace
      labels    = { app = each.key }
      annotations = {
        "ace-runtime/git-url"    = each.value.git_url
        "ace-runtime/git-commit" = local.bar[each.key].git_commit
        "ace-runtime/bar-name"   = local.bar_name[each.key]
      }
    }
    spec = merge({
      license = {
        accept  = var.license_accept
        license = each.value.license
        use     = each.value.license_use
      }
      version  = each.value.ace_version
      replicas = each.value.replicas
      barURL   = [local.bar_url[each.key]]
      template = {
        spec = {
          containers = [{
            name = "runtime"
            resources = {
              requests = { cpu = each.value.cpu_request, memory = each.value.memory_request }
              limits   = { cpu = each.value.cpu_limit, memory = each.value.memory_limit }
            }
          }]
        }
      }
      }, local.set_configurations[each.key] ? {
      configurations = local.configurations[each.key]
    } : {})
  })

  lifecycle {
    precondition {
      condition     = local.bar_url[each.key] != null
      error_message = "Runtime ${each.key}: BAR ${local.bar_name[each.key]}.bar was not found in the Dashboard after upload (GET ${local.dashboard_api_url}/api/v1/bar-files)."
    }
  }
}

resource "null_resource" "wait_for_runtime" {
  for_each   = local.rt
  depends_on = [terraform_data.wait_for, kubectl_manifest.integration_runtime]

  triggers = {
    spec = sha256(kubectl_manifest.integration_runtime[each.key].yaml_body)
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KUBECONFIG = local.kubeconfig
    }
    command = <<-EOT
      set -u
      echo "Waiting for IntegrationRuntime ${each.key} to become Ready..."
      for i in $(seq 1 ${var.runtime_wait_retries}); do
        PHASE=$(kubectl get integrationruntimes.appconnect.ibm.com ${each.key} \
          -n ${var.namespace} -o jsonpath='{.status.phase}' 2>/dev/null || true)
        echo "Attempt $i: IntegrationRuntime ${each.key} phase = $${PHASE:-<none>}"
        if [ "$PHASE" = "Ready" ]; then
          echo "IntegrationRuntime ${each.key} is ready."
          exit 0
        fi
        if [ "$PHASE" = "Failed" ]; then
          kubectl get integrationruntimes.appconnect.ibm.com ${each.key} -n ${var.namespace} \
            -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}' || true
          exit 1
        fi
        sleep 20
      done
      echo "Timed out. Check: kubectl describe integrationruntimes.appconnect.ibm.com ${each.key} -n ${var.namespace}"
      exit 1
    EOT
  }
}

data "kubernetes_resource" "integration_runtime" {
  for_each   = local.rt
  depends_on = [null_resource.wait_for_runtime]

  api_version = "appconnect.ibm.com/v1beta1"
  kind        = "IntegrationRuntime"
  metadata {
    name      = each.key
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

##############################################################################
# State moves from the single-runtime version of this module (its app_name
# was flightdetails by default). Another name: tofu state mv.
##############################################################################

moved {
  from = null_resource.bar
  to   = null_resource.bar["flightdetails"]
}
moved {
  from = null_resource.e2em_config[0]
  to   = null_resource.e2em_config["flightdetails"]
}
moved {
  from = kubectl_manifest.integration_runtime
  to   = kubectl_manifest.integration_runtime["flightdetails"]
}
moved {
  from = null_resource.wait_for_runtime
  to   = null_resource.wait_for_runtime["flightdetails"]
}
