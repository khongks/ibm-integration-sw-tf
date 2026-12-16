#!/usr/bin/env bash
#
# Post-install configuration of IBM API Connect 12.1.x (Cloud Manager, admin org):
#
#   mail         SMTP mail server + cloud notification sender
#   analytics    register the analytics service (AnalyticsCluster aiEndpoint)
#   gateway      register the DataPower API Gateway (GatewayCluster), link analytics
#   portal       register the Developer Portal (DevPortalCluster)
#   nanogateway  register the DataPower Nano Gateway (NanoGatewayCluster), link analytics
#   eventgateway Event Endpoint Management as an Event Gateway Service (not in "all")
#   fedapim      connect Federated API Management (FederatedAPIManagementCluster):
#                Cloud Manager "API control plane" settings, mTLS (not in "all")
#
# Talks to the platform REST API with curl + jq (no apic toolkit needed).
# Endpoints are read from the subsystem CRs in $APIC_NAMESPACE, so it works
# for any install of this repo. Subsystems that aren't installed are skipped.
# Every step is idempotent: an object that already exists (by name) is updated
# or left alone, so the script can be re-run.
#
# usage: configure-apic.sh [-c config.env] [step ...]     (default: all)
#   e.g. ./configure-apic.sh -c my.env
#        ./configure-apic.sh -c my.env mail
#
# Requires: kubectl (logged in to the cluster), curl, jq, openssl (nanogateway).

set -euo pipefail

STEPS_ALL="mail analytics gateway portal nanogateway"

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

CONFIG=""
while getopts "c:h" opt; do
  case $opt in
    c) CONFIG=$OPTARG ;;
    h) usage 0 ;;
    *) usage 1 ;;
  esac
done
shift $((OPTIND - 1))
STEPS=${*:-all}
[ "$STEPS" = "all" ] && STEPS=$STEPS_ALL

if [ -n "$CONFIG" ]; then
  [ -f "$CONFIG" ] || { echo "Config file not found: $CONFIG" >&2; exit 1; }
  # shellcheck disable=SC1090
  set -a; . "$CONFIG"; set +a
fi

#############################################################################
# Settings (see configure-apic.env.example)
#############################################################################
APIC_NAMESPACE=${APIC_NAMESPACE:-apic}
APIC_ADMIN_USER=${APIC_ADMIN_USER:-admin}
APIC_ADMIN_REALM=${APIC_ADMIN_REALM:-admin/default-idp-1}
APIC_INSECURE=${APIC_INSECURE:-true} # platform API often uses a cluster-issued cert
AZ=${APIC_AVAILABILITY_ZONE:-availability-zone-default}

SMTP_NAME=${SMTP_NAME:-smtp-server}
SMTP_HOST=${SMTP_HOST:-}
SMTP_PORT=${SMTP_PORT:-25}
SMTP_USER=${SMTP_USER:-}
SMTP_PASSWORD=${SMTP_PASSWORD:-}
SMTP_TLS_CLIENT_PROFILE=${SMTP_TLS_CLIENT_PROFILE:-} # e.g. tls-client-profile-default (TLS/STARTTLS servers)
SMTP_SENDER_NAME=${SMTP_SENDER_NAME:-API Connect}
SMTP_SENDER_EMAIL=${SMTP_SENDER_EMAIL:-}

ANALYTICS_SERVICE_NAME=${ANALYTICS_SERVICE_NAME:-analytics-service}
GATEWAY_SERVICE_NAME=${GATEWAY_SERVICE_NAME:-gateway-service}
PORTAL_SERVICE_NAME=${PORTAL_SERVICE_NAME:-portal-service}
NANO_SERVICE_NAME=${NANO_SERVICE_NAME:-nano-gateway-service}
NANO_API_ENDPOINT_BASE=${NANO_API_ENDPOINT_BASE:-} # default https://api.<gatewayDomain>
LINK_ANALYTICS=${LINK_ANALYTICS:-true}             # associate gateways with the analytics service

FAM_ENABLED=${FAM_ENABLED:-true}                     # false switches the API control plane connection off
FAM_HEARTBEAT_INTERVAL=${FAM_HEARTBEAT_INTERVAL:-60}     # seconds (0-86400)
FAM_METRICS_SYNC_INTERVAL=${FAM_METRICS_SYNC_INTERVAL:-60} # seconds (0-86400)
FAM_RUNTIME_NAME=${FAM_RUNTIME_NAME:-}                 # name of this API Connect in FAM; default: the cloud name
FAM_AUTH_TYPE=${FAM_AUTH_TYPE:-mTLS}                  # mTLS (FAM in this cluster) | apikey (IBM SaaS API Control Plane)
FAM_ENDPOINT=${FAM_ENDPOINT:-}                         # apikey: control plane URL (mTLS: FAM adminEndpoint)
FAM_UI_ENDPOINT=${FAM_UI_ENDPOINT:-}                   # apikey: control plane UI URL (default: FAM_ENDPOINT)
FAM_TLS_CLIENT_PROFILE=${FAM_TLS_CLIENT_PROFILE:-}     # default: control-plane-api-admin-client-default (mTLS), tls-client-profile-default (apikey)
FAM_INSTANCE_ID=${FAM_INSTANCE_ID:-}                   # apikey: SaaS service instance id
FAM_API_KEY=${FAM_API_KEY:-}                           # apikey: SaaS API key (secret)

# eventgateway: Event Endpoint Management as an Event Gateway Service
EEM_NAMESPACE=${EEM_NAMESPACE:-eem}                    # EventEndpointManagement + EventGateway namespace
EEM_INSTANCE=${EEM_INSTANCE:-}                         # EventEndpointManagement name (default: the first one)
EEM_GATEWAY=${EEM_GATEWAY:-}                           # EventGateway name (default: the first one)
EEM_SERVICE_NAME=${EEM_SERVICE_NAME:-event-gateway-service}
EEM_MTLS=${EEM_MTLS:-false}                            # also require mTLS (JWT is always on)
EEM_CLIENT_SUBJECT_DN=${EEM_CLIENT_SUBJECT_DN:-}       # mTLS: default the subject of <eem>-ibm-eem-manager tls.crt
EEM_APIC_CA_SECRET=${EEM_APIC_CA_SECRET:-}             # APIC CA secret (key ca.crt) in APIC_NAMESPACE; default *-ingress-ca
EEM_JWKS_URL=${EEM_JWKS_URL:-}                         # default: ManagementCluster status jwksUrl
EEM_WAIT_RETRIES=${EEM_WAIT_RETRIES:-40}               # x15s for the manager to be Running again

#############################################################################
# Helpers
#############################################################################
for c in kubectl curl jq; do
  command -v "$c" >/dev/null || { echo "Missing required command: $c" >&2; exit 1; }
done

log()  { printf "\n==> %s\n" "$*" >&2; }
info() { printf "    %s\n" "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

CURL_OPTS=(-sS)
[ "$APIC_INSECURE" = "true" ] && CURL_OPTS+=(-k)

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# First CR of a kind in the namespace, as JSON ("" if none).
cr() {
  kubectl get "$1" -n "$APIC_NAMESPACE" -o json 2>/dev/null | jq -c '.items[0] // empty'
}
# status.endpoints[name].uri of a CR (JSON), without trailing slash.
endpoint() { jq -r --arg n "$2" '.status.endpoints[]? | select(.name == $n) | .uri' <<<"$1" | sed 's:/*$::'; }
require_running() { # $1 CR json, $2 label
  local phase; phase=$(jq -r '.status.phase // "Unknown"' <<<"$1")
  [ "$phase" = "Running" ] || die "$2 is not Running yet (phase: $phase). Re-run when it is Ready."
}

# api_call METHOD PATH|URL [JSON] -> prints the HTTP code; the body is in $WORK/resp.
# PATH is relative to /api; an object's own url (http[s]://...) is used as is.
api_call() {
  local method=$1 path=$2 body=${3:-} target
  case $path in http://* | https://*) target=$path ;; *) target=$PLATFORM_API/api$path ;; esac
  local args=("${CURL_OPTS[@]}" -X "$method" -o "$WORK/resp" -w '%{http_code}'
    -H "Authorization: Bearer $TOKEN" -H 'Accept: application/json')
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' --data-binary @-)
  printf '%s' "$body" | curl "${args[@]}" "$target" || die "$method $path: connection failed"
}
api_error() { jq -c '.message // .' "$WORK/resp" 2>/dev/null || cat "$WORK/resp"; }

# api METHOD PATH|URL [JSON] -> prints the response body; dies on HTTP >= 400.
api() {
  local code
  code=$(api_call "$@")
  [ "$code" -lt 400 ] || die "$1 $2 -> HTTP $code: $(api_error)"
  cat "$WORK/resp"
}
# api_get PATH -> body, or "" on 404.
api_get() {
  local code
  code=$(curl "${CURL_OPTS[@]}" -o "$WORK/resp" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" -H 'Accept: application/json' "$PLATFORM_API/api$1")
  case $code in
    2*) cat "$WORK/resp" ;;
    404) echo "" ;;
    *) die "GET $1 -> HTTP $code: $(cat "$WORK/resp")" ;;
  esac
}

# find_obj COLLECTION_PATH NAME -> the object (JSON) with that name, or "".
# Looked up in the collection list, so it also works for versioned objects
# (TLS profiles), whose url is .../<id>, not .../<name>.
find_obj() {
  api GET "$1" | jq -c --arg n "$2" '[.results[]? | select(.name == $n)] | first // empty'
}

# upsert COLLECTION_PATH NAME JSON -> prints the object's url.
# Absent (by name): POST the whole body to the collection.
# Present: PATCH, through the object's own url, only the fields that differ from
# what is stored (nothing differs -> no call). Fields the API reports as read
# only after creation ("The X property is read only", e.g. a gateway's
# api_endpoint_base) are dropped and the PATCH retried; if their value differs,
# a warning says the service must be deleted and registered again to change it.
upsert() {
  local coll=$1 name=$2 body=$3 obj url diff code field i
  obj=$(find_obj "$coll" "$name")
  if [ -z "$obj" ]; then
    info "absent:  ${coll##*/} $name -> creating"
    api POST "$coll" "$body" | jq -r .url
    return
  fi
  url=$(jq -r .url <<<"$obj")
  # Secrets (passwords, keys) are never returned, so they always count as changed.
  diff=$(jq -c --argjson cur "$obj" 'with_entries(select(.value != $cur[.key]))' <<<"$body")
  if [ "$diff" = "{}" ]; then
    info "present: ${coll##*/} $name -> up to date"
    echo "$url"
    return
  fi
  info "present: ${coll##*/} $name -> updating $(jq -r 'keys | join(", ")' <<<"$diff")"
  for i in 1 2 3 4 5 6 7 8 9 10; do
    code=$(api_call PATCH "$url" "$diff")
    [ "$code" -lt 400 ] && { echo "$url"; return; }
    field=$(api_error | grep -oE 'The [A-Za-z0-9_]+ property is read only' | head -n1 | awk '{print $2}')
    [ "$code" = 400 ] && [ -n "$field" ] || die "PATCH $url -> HTTP $code: $(api_error)"
    info "WARNING: $field can't be changed on an existing ${coll##*/} (has $(jq -c --arg f "$field" '.[$f]' <<<"$obj"), wanted $(jq -c --arg f "$field" '.[$f]' <<<"$diff")). Delete $name in Cloud Manager and re-run to change it."
    diff=$(jq -c --arg f "$field" 'del(.[$f])' <<<"$diff")
    if [ "$diff" = "{}" ]; then echo "$url"; return; fi
  done
  die "PATCH $url: too many read-only fields"
}

# URL of a predefined admin-org TLS client/server profile: the first of the
# given names that exists (newer names first, older ones as fallback).
#   profile_url tls-client-profiles gateway-management-client-default
profile_url() {
  local kind=$1 list name url
  shift
  list=$(api GET "/orgs/admin/$kind")
  for name in "$@"; do
    url=$(jq -r --arg n "$name" '[.results[] | select(.name == $n)] | first | .url // empty' <<<"$list")
    if [ -n "$url" ]; then
      info "$kind: $name"
      echo "$url"
      return
    fi
  done
  die "none of $kind [$*] found in the admin org (have: $(jq -r '[.results[].name] | unique | join(", ")' <<<"$list"))"
}

#############################################################################
# Login (Cloud Manager admin, password grant with the cluster's CLI client)
#############################################################################
MGMT=$(cr managementclusters.management.apiconnect.ibm.com)
[ -n "$MGMT" ] || die "No ManagementCluster in namespace $APIC_NAMESPACE"
require_running "$MGMT" "ManagementCluster"
PLATFORM_API=$(endpoint "$MGMT" platformApi)
MGMT_NAME=$(jq -r .metadata.name <<<"$MGMT")

PW_SOURCE=given
if [ -z "${APIC_ADMIN_PASSWORD:-}" ]; then
  PW_SOURCE=secret
  APIC_ADMIN_PASSWORD=$(kubectl get secret "$MGMT_NAME-admin-secret" -n "$APIC_NAMESPACE" \
    -o jsonpath='{.data.password}' 2>/dev/null | base64 -d) ||
    die "Set APIC_ADMIN_PASSWORD (secret $MGMT_NAME-admin-secret not readable)"
fi
if [ -z "${APIC_CLIENT_ID:-}" ]; then
  CRED=$(kubectl get secret "$MGMT_NAME-cli-cred" -n "$APIC_NAMESPACE" \
    -o jsonpath='{.data.credential\.json}' | base64 -d) ||
    die "Set APIC_CLIENT_ID/APIC_CLIENT_SECRET (secret $MGMT_NAME-cli-cred not readable)"
  APIC_CLIENT_ID=$(jq -r .id <<<"$CRED")
  APIC_CLIENT_SECRET=$(jq -r .secret <<<"$CRED")
fi

log "Logging in to $PLATFORM_API as $APIC_ADMIN_USER ($APIC_ADMIN_REALM)"
TOKEN=$(jq -n --arg u "$APIC_ADMIN_USER" --arg p "$APIC_ADMIN_PASSWORD" --arg r "$APIC_ADMIN_REALM" \
  --arg i "$APIC_CLIENT_ID" --arg s "$APIC_CLIENT_SECRET" \
  '{username:$u, password:$p, realm:$r, client_id:$i, client_secret:$s, grant_type:"password"}' |
  curl "${CURL_OPTS[@]}" -H 'Content-Type: application/json' -H 'Accept: application/json' \
    --data-binary @- "$PLATFORM_API/api/token" | jq -r '.access_token // empty')
if [ -z "$TOKEN" ]; then
  if [ "$PW_SOURCE" = "secret" ]; then
    die "Login failed with the initial password from secret $MGMT_NAME-admin-secret.
       If it was changed at first Cloud Manager login, set the current one:
         tofu:   api_connect.post_install.admin_password (or admin_password in api-connect/post-install)
         script: APIC_ADMIN_PASSWORD"
  else
    die "Login failed with the admin password that was set (post_install.admin_password /
       APIC_ADMIN_PASSWORD). Check it by logging in to Cloud Manager: $(endpoint "$MGMT" admin)"
  fi
fi
info "ok"

AZ_PATH="/orgs/admin/availability-zones/$AZ"
api_get "$AZ_PATH" | jq -e .name >/dev/null || die "Availability zone '$AZ' not found"

#############################################################################
# Steps
#############################################################################
step_mail() {
  log "Mail server"
  if [ -z "$SMTP_HOST" ] || [ -z "$SMTP_SENDER_EMAIL" ]; then
    info "skipped: set SMTP_HOST and SMTP_SENDER_EMAIL"; return
  fi
  local body url tls_url=""
  [ -n "$SMTP_TLS_CLIENT_PROFILE" ] && tls_url=$(profile_url tls-client-profiles "$SMTP_TLS_CLIENT_PROFILE")
  body=$(jq -n --arg n "$SMTP_NAME" --arg h "$SMTP_HOST" --argjson port "$SMTP_PORT" \
    --arg u "$SMTP_USER" --arg p "$SMTP_PASSWORD" --arg t "$tls_url" '
    {name:$n, title:$n, host:$h, port:$port}
    + (if $u != "" then {credentials:{username:$u, password:$p}} else {} end)
    + (if $t != "" then {tls_client_profile_url:$t} else {} end)')
  url=$(upsert /orgs/admin/mail-servers "$SMTP_NAME" "$body")

  info "cloud settings: notifications from \"$SMTP_SENDER_NAME\" <$SMTP_SENDER_EMAIL>"
  api PUT /cloud/settings "$(jq -n --arg m "$url" --arg n "$SMTP_SENDER_NAME" --arg e "$SMTP_SENDER_EMAIL" \
    '{mail_server_url:$m, email_sender:{name:$n, address:$e}}')" >/dev/null
}

ANALYTICS_URL=""
analytics_url() { # url of the registered analytics service ("" if none)
  [ -n "$ANALYTICS_URL" ] || ANALYTICS_URL=$(find_obj "$AZ_PATH/analytics-services" "$ANALYTICS_SERVICE_NAME" | jq -r '.url // empty')
  echo "$ANALYTICS_URL"
}

step_analytics() {
  log "Analytics service"
  local a7s ep tls body
  a7s=$(cr analyticsclusters.analytics.apiconnect.ibm.com)
  [ -n "$a7s" ] || { info "skipped: no AnalyticsCluster"; return; }
  require_running "$a7s" "AnalyticsCluster"
  ep=$(endpoint "$a7s" aiEndpoint)
  # 12.x: analytics-ingestion-default; analytics-client-default on older releases
  tls=$(profile_url tls-client-profiles analytics-ingestion-default analytics-client-default)
  body=$(jq -n --arg n "$ANALYTICS_SERVICE_NAME" --arg e "$ep" --arg t "$tls" \
    '{name:$n, title:$n, endpoint:$e, client_endpoint_tls_client_profile_url:$t}')
  ANALYTICS_URL=$(upsert "$AZ_PATH/analytics-services" "$ANALYTICS_SERVICE_NAME" "$body")
  info "endpoint: $ep"
}

# register_gateway NAME TYPE MGMT_ENDPOINT API_ENDPOINT_BASE SNI_TLS_SERVER_PROFILE_URL
register_gateway() {
  local name=$1 type=$2 ep=$3 api_base=$4 sni_tls=$5 integ tls body a_url=""
  integ=$(api GET "/cloud/integrations/gateway-service/$type" | jq -r .url)
  # Each gateway type has its own management client certificate, bound to its
  # predefined TLS client profile (management apim defaultClientProfileName).
  case $type in
    datapower-nano-gateway) tls=$(profile_url tls-client-profiles datapower-nano-gateway-mgmt-client-default) ;;
    *) tls=$(profile_url tls-client-profiles gateway-management-client-default) ;;
  esac

  # Analytics is linked in the same create/update. A Nano Gateway needs it under
  # call-volume licensing (ANALYTICS_REQUIRED_FOR_CALL_VOLUME_LICENSING).
  if [ "$LINK_ANALYTICS" = "true" ]; then
    a_url=$(analytics_url)
    if [ -n "$a_url" ]; then
      info "analytics:  $ANALYTICS_SERVICE_NAME"
    else
      info "analytics:  not registered, not linked (run the analytics step first)"
    fi
  fi

  body=$(jq -n --arg n "$name" --arg ty "$type" --arg i "$integ" --arg e "$ep" --arg b "$api_base" \
    --arg t "$tls" --arg s "$sni_tls" --arg a "$a_url" '
    {name:$n, title:$n, runtime_name:$n, gateway_service_type:$ty, integration_url:$i,
     endpoint:$e, api_endpoint_base:$b, tls_client_profile_url:$t,
     visibility:{type:"public"}, sni:[{host:"*", tls_server_profile_url:$s}]}
    + (if $a != "" then {analytics_service_url:$a} else {} end)')
  upsert "$AZ_PATH/gateway-services" "$name" "$body" >/dev/null
  info "management: $ep"
  info "API base:   $api_base"
}

step_gateway() {
  log "DataPower API Gateway service"
  local gw
  gw=$(cr gatewayclusters.gateway.apiconnect.ibm.com)
  [ -n "$gw" ] || { info "skipped: no GatewayCluster"; return; }
  require_running "$gw" "GatewayCluster"
  register_gateway "$GATEWAY_SERVICE_NAME" datapower-api-gateway \
    "$(endpoint "$gw" gatewayManager)" "$(endpoint "$gw" gateway)" \
    "$(profile_url tls-server-profiles tls-server-profile-default)"
}

step_portal() {
  log "Developer Portal service"
  local ptl ep web body ptype integ tls tls_name
  # The client certificate management presents comes from the TLS client profile
  # (endpoint_tls_client_profile_url), each predefined profile carrying one cert:
  #   devportal  DevPortalCluster (12.x)  devportal-admin-client-default  CN=devportal-admin-client
  #   cms        PortalCluster (Drupal)   portal-api-admin-default        CN=portal-admin-client
  # Without it the CMS one is used, and a Developer Portal answers 403
  # "Certificate subject ineligible".
  ptl=$(cr devportalclusters.devportal.apiconnect.ibm.com)
  if [ -n "$ptl" ]; then
    ptype=devportal tls_name=devportal-admin-client-default
    ep=$(endpoint "$ptl" devportalAdmin)
    web=$(endpoint "$ptl" devportalWeb)
  else
    ptl=$(cr portalclusters.portal.apiconnect.ibm.com)
    [ -n "$ptl" ] || { info "skipped: no DevPortalCluster/PortalCluster"; return; }
    ptype=cms tls_name=portal-api-admin-default
    ep=$(endpoint "$ptl" portalAdmin)
    web=$(endpoint "$ptl" portalWeb)
  fi
  require_running "$ptl" "Portal ($ptype)"
  # The type must match the integration, and a missing integration_url defaults
  # to .../portal-service/cms (else 400 PORTAL_SERVICE_TYPE_INCORRECT): send both.
  integ=$(api GET "/cloud/integrations/portal-service/$ptype" | jq -r .url)
  tls=$(profile_url tls-client-profiles "$tls_name")
  body=$(jq -n --arg n "$PORTAL_SERVICE_NAME" --arg e "$ep" --arg w "$web" --arg ty "$ptype" --arg i "$integ" --arg t "$tls" '
    {name:$n, title:$n, runtime_name:$n, portal_service_type:$ty, integration_url:$i,
     endpoint:$e, endpoint_tls_client_profile_url:$t, web_endpoint_base:$w, visibility:{type:"public"}}')
  upsert "$AZ_PATH/portal-services" "$PORTAL_SERVICE_NAME" "$body" >/dev/null
  info "type:  $ptype"
  info "admin: $ep"
  info "web:   $web"
}

# The Nano Gateway needs a TLS server profile whose certificate matches its API
# host (as IBM's register_gateway_portals_in_target.py does). The keystore holds a
# self-signed cert for <host> plus *.<gatewayDomain>; replace it with a CA-signed
# one in Cloud Manager if API consumers must trust it.
nano_tls_server_profile() { # $1 gateway domain, $2 API host -> profile url
  local domain=$1 host=$2 ks="nano-gw-keystore-$NANO_SERVICE_NAME" tsp="nano-gw-tls-server-profile-$NANO_SERVICE_NAME"
  local summary="self-signed for $host and *.$domain" ks_obj ks_url

  # Keystore. Its summary records the hosts the certificate covers: present with
  # the same hosts -> keep it (a new cert on every run would only churn); present
  # with other hosts, or absent -> generate a certificate and update/create it.
  ks_obj=$(find_obj /orgs/admin/keystores "$ks")
  if [ -n "$ks_obj" ] && [ "$(jq -r '.summary // ""' <<<"$ks_obj")" = "$summary" ]; then
    info "present: keystores $ks -> up to date ($summary)"
    ks_url=$(jq -r .url <<<"$ks_obj")
  else
    command -v openssl >/dev/null || die "openssl is required for the nano gateway keystore"
    openssl req -x509 -nodes -newkey rsa:4096 -sha256 -days 730 \
      -keyout "$WORK/nano.key" -out "$WORK/nano.crt" -subj "/O=IBM API Connect/CN=$host" \
      -addext "subjectAltName=DNS:$host,DNS:*.$domain" 2>/dev/null
    ks_url=$(upsert /orgs/admin/keystores "$ks" "$(jq -n --arg n "$ks" --arg s "$summary" \
      --rawfile pem <(cat "$WORK/nano.crt" "$WORK/nano.key") '{name:$n, title:$n, summary:$s, keystore:$pem}')")
  fi

  upsert /orgs/admin/tls-server-profiles "$tsp" "$(jq -n --arg n "$tsp" --arg k "$ks_url" '
    {name:$n, title:$n, version:"1.0.0", keystore_url:$k, mutual_authentication:"none",
     limit_renegotiation:true, protocols:["tls_v1.2","tls_v1.3"]}')"
}

step_nanogateway() {
  log "DataPower Nano Gateway service"
  local ngw ep domain base host tsp
  ngw=$(cr nanogatewayclusters.nanogateway.apiconnect.ibm.com)
  [ -n "$ngw" ] || { info "skipped: no NanoGatewayCluster"; return; }
  require_running "$ngw" "NanoGatewayCluster"
  ep=$(endpoint "$ngw" mgmtEndpoint)
  domain=$(jq -r '.spec.gatewayDomain' <<<"$ngw")
  base=${NANO_API_ENDPOINT_BASE:-https://api.$domain}
  host=${base#https://}; host=${host%%/*}
  tsp=$(nano_tls_server_profile "$domain" "$host")
  register_gateway "$NANO_SERVICE_NAME" datapower-nano-gateway "$ep" "$base" "$tsp"
}

# Federated API Management = the "API control plane" in Cloud Manager settings
# (cloud settings api_cp_setting). Management connects to the FAM admin endpoint
# over mTLS with the predefined profile control-plane-api-admin-client-default,
# whose certificate (CN=federatedapimanagement-admin-client) is the one the
# FederatedAPIManagementCluster accepts (spec.adminClientSubjectDN).
step_fedapim() {
  log "Federated API Management (API control plane, $FAM_AUTH_TYPE)"
  local fam admin ui tls tlsname cur want creds='{}' force=false
  case $FAM_AUTH_TYPE in
    mTLS)
      # FederatedAPIManagementCluster in this namespace: mTLS to its admin endpoint
      # (client cert CN=federatedapimanagement-admin-client = spec.adminClientSubjectDN).
      fam=$(cr federatedapimanagementclusters.federatedapimanagement.apiconnect.ibm.com)
      [ -n "$fam" ] || { info "skipped: no FederatedAPIManagementCluster"; return; }
      require_running "$fam" "FederatedAPIManagementCluster"
      admin=$(endpoint "$fam" adminEndpoint)
      ui=$(endpoint "$fam" uiEndpoint)
      [ -n "$admin" ] || die "FederatedAPIManagementCluster has no adminEndpoint in status.endpoints"
      tlsname=${FAM_TLS_CLIENT_PROFILE:-control-plane-api-admin-client-default}
      ;;
    apikey)
      # IBM SaaS API Control Plane: instance id + API key (token from the SaaS IAM).
      [ -n "$FAM_ENDPOINT" ] || die "FAM_AUTH_TYPE=apikey needs the control plane URL (fedapim.endpoint)"
      [ -n "$FAM_INSTANCE_ID" ] && [ -n "$FAM_API_KEY" ] \
        || die "FAM_AUTH_TYPE=apikey needs fedapim.instance_id and fedapim.api_key"
      admin=$FAM_ENDPOINT
      ui=${FAM_UI_ENDPOINT:-$FAM_ENDPOINT}
      tlsname=${FAM_TLS_CLIENT_PROFILE:-tls-client-profile-default}
      creds=$(jq -cn --arg i "$FAM_INSTANCE_ID" --arg k "$FAM_API_KEY" '{instance_id:$i, api_key:$k}')
      force=true   # the API key can't be compared reliably: always send
      ;;
    *) die "FAM_AUTH_TYPE must be mTLS or apikey (got '$FAM_AUTH_TYPE')" ;;
  esac
  tls=$(profile_url tls-client-profiles "$tlsname")

  cur=$(api GET /cloud/settings | jq -c '.api_cp_setting // {}')
  # Keep the runtime id (default: the cloud id) and, unless set, the runtime name.
  want=$(jq -cn --argjson cur "$cur" --arg a "$admin" --arg u "$ui" --arg t "$tls" \
    --arg at "$FAM_AUTH_TYPE" --argjson cr "$creds" \
    --argjson en "$FAM_ENABLED" --argjson hb "$FAM_HEARTBEAT_INTERVAL" \
    --argjson ms "$FAM_METRICS_SYNC_INTERVAL" --arg rn "$FAM_RUNTIME_NAME" '
    {enabled:$en, authenticationType:$at,
     endpoint:{endpoint:$a, tls_client_profile_url:$t},
     heartbeat_interval:$hb, metrics_sync_interval:$ms}
    + (if $u != "" then {ui_endpoint:{endpoint:$u, tls_client_profile_url:$t}} else {} end)
    + (if $cr != {} then {credentials:$cr} else {} end)
    + (if $cur.apic_runtime_id then {apic_runtime_id:$cur.apic_runtime_id} else {} end)
    + (if $rn != "" then {apic_runtime_name:$rn}
       elif $cur.apic_runtime_name then {apic_runtime_name:$cur.apic_runtime_name} else {} end)')

  # Compare only the fields this step sets (the API adds iam_endpoint etc.).
  if ! $force && [ "$(jq -c --argjson w "$want" 'with_entries(select(.key as $k | $w | has($k))) | to_entries | sort_by(.key)' <<<"$cur")" = \
       "$(jq -c 'to_entries | sort_by(.key)' <<<"$want")" ]; then
    info "present: api_cp_setting -> up to date"
  else
    info "$([ "$cur" = "{}" ] && echo "absent:  api_cp_setting -> setting" || echo "present: api_cp_setting -> updating")"
    api PUT /cloud/settings "$(jq -cn --argjson w "$want" '{api_cp_setting:$w}')" >/dev/null
  fi
  info "enabled:   $FAM_ENABLED ($FAM_AUTH_TYPE, $tlsname)"
  info "endpoint:  $admin"
  info "UI:        ${ui:-<none>}"
  [ "$FAM_AUTH_TYPE" = apikey ] && info "instance:  $FAM_INSTANCE_ID"
  info "intervals: heartbeat ${FAM_HEARTBEAT_INTERVAL}s, metrics sync ${FAM_METRICS_SYNC_INTERVAL}s"
}

# Event Endpoint Management as an Event Gateway Service (IBM docs: "Configure an
# Event Manager as an Event Gateway Service"):
#   EEM:  secret apim-cpd (APIC ingress CA) + spec.manager.apic.jwks.endpoint
#         (+ clientSubjectDN for mTLS) + tls.trustedCertificates, wait for Running
#   APIC: truststore (EEM CA) [+ keystore (EEM manager cert) for mTLS], TLS client
#         profile (insecure server connections allowed, as documented), and the
#         event-gateway service: endpoint = EEM "apic" route, API invocation
#         endpoint = <EventGateway route host>:443
eem_cr() { # $1 kind (plural.group), $2 name ("" = first) -> JSON
  if [ -n "$2" ]; then
    kubectl get "$1" "$2" -n "$EEM_NAMESPACE" -o json 2>/dev/null || true
  else
    kubectl get "$1" -n "$EEM_NAMESPACE" -o json 2>/dev/null | jq -c '.items[0] // empty'
  fi
}
eem_wait_running() { # $1 name
  local i phase
  for i in $(seq 1 "$EEM_WAIT_RETRIES"); do
    phase=$(kubectl get eventendpointmanagements.events.ibm.com "$1" -n "$EEM_NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    case $phase in Running | Ready) info "manager $1: $phase"; return ;; esac
    [ $((i % 4)) = 1 ] && info "waiting for manager $1 (phase ${phase:-<none>})"
    sleep 15
  done
  die "EventEndpointManagement $1 is not Running (phase ${phase:-<none>}). Check: kubectl describe eventendpointmanagement $1 -n $EEM_NAMESPACE"
}
# After a CR change the operator updates StatefulSet <name>-ibm-eem-manager and the
# pod restarts, while the CR still says Running (the old pod). Wait for the new
# generation to roll out ($1 name, $2 StatefulSet generation before the change).
eem_wait_rollout() {
  local sts="$1-ibm-eem-manager" i gen=""
  kubectl get statefulset "$sts" -n "$EEM_NAMESPACE" >/dev/null 2>&1 || { info "no StatefulSet $sts, not waiting for a rollout"; return; }
  for i in $(seq 1 12); do # up to 2 min for the operator to update it
    gen=$(kubectl get statefulset "$sts" -n "$EEM_NAMESPACE" -o jsonpath='{.metadata.generation}' 2>/dev/null || true)
    [ -n "$gen" ] && [ "$gen" != "$2" ] && break
    sleep 10
  done
  if [ "$gen" = "$2" ]; then
    info "StatefulSet $sts unchanged (no restart needed)"
    return
  fi
  info "waiting for StatefulSet $sts to roll out (generation $gen)"
  kubectl rollout status "statefulset/$sts" -n "$EEM_NAMESPACE" --timeout="$((EEM_WAIT_RETRIES * 15))s" >/dev/null ||
    die "StatefulSet $sts did not roll out. Check: kubectl get pods -n $EEM_NAMESPACE"
}
# Wait until $1 (https URL) completes a TLS handshake: the route can exist before
# the manager listens on it.
wait_tls() {
  local i
  for i in $(seq 1 "$EEM_WAIT_RETRIES"); do
    curl -sk --max-time 10 -o /dev/null "$1" && { info "reachable: $1"; return; }
    [ $((i % 4)) = 1 ] && info "waiting for $1 to accept TLS connections"
    sleep 15
  done
  die "$1 does not accept TLS connections. Check the route and kubectl get pods -n $EEM_NAMESPACE"
}
route_host() { # $1 namespace, $2 name suffix -> host of the first route whose name ends with it
  # EEM routes may use spec.subdomain: the generated host is then only in status.ingress.
  kubectl get routes -n "$1" -o json 2>/dev/null |
    jq -r --arg s "$2" '[.items[] | select(.metadata.name | endswith($s)) | (.spec.host // .status.ingress[0].host)] | map(select(. != null)) | first // empty'
}

step_eventgateway() {
  log "Event Endpoint Management: Event Gateway Service"
  local eem egw name gw_name ca_secret jwks dn want cur patch mgmt_ep gw_host sec tsp tls_url ts_url ks_url integ body gen0 i

  eem=$(eem_cr eventendpointmanagements.events.ibm.com "$EEM_INSTANCE")
  [ -n "$eem" ] || { info "skipped: no EventEndpointManagement in $EEM_NAMESPACE"; return; }
  name=$(jq -r .metadata.name <<<"$eem")
  egw=$(eem_cr eventgateways.events.ibm.com "$EEM_GATEWAY")
  [ -n "$egw" ] || die "No EventGateway in $EEM_NAMESPACE: the API invocation endpoint is the Event Gateway route"
  gw_name=$(jq -r .metadata.name <<<"$egw")

  # 1. EEM trusts API Connect: its ingress CA (signs the platform API, hence the JWKS URL).
  jwks=${EEM_JWKS_URL:-$(jq -r '.status.endpoints[]? | select(.name == "jwksUrl") | .uri' <<<"$MGMT")}
  [ -n "$jwks" ] || jwks="$PLATFORM_API/api/cloud/oauth2/certs"
  ca_secret=${EEM_APIC_CA_SECRET:-$(kubectl get secrets -n "$APIC_NAMESPACE" -o name | sed 's|.*/||' | grep -E '(^|-)ingress-ca$' | head -n1 || true)}
  [ -n "$ca_secret" ] || die "No *-ingress-ca secret in $APIC_NAMESPACE: set EEM_APIC_CA_SECRET (apic_integration.apic_ca_secret)"
  kubectl get secret "$ca_secret" -n "$APIC_NAMESPACE" -o jsonpath='{.data.ca\.crt}' | base64 -d > "$WORK/apic-ca.crt"
  [ -s "$WORK/apic-ca.crt" ] || die "Secret $ca_secret in $APIC_NAMESPACE has no ca.crt"
  kubectl create secret generic apim-cpd -n "$EEM_NAMESPACE" --from-file=ca.crt="$WORK/apic-ca.crt" \
    --dry-run=client -o yaml | kubectl label --local -f - ibm-integration-tf/owner=event-endpoint-mgmt -o yaml |
    kubectl apply -f - >/dev/null
  info "secret:  $EEM_NAMESPACE/apim-cpd (CA from $APIC_NAMESPACE/$ca_secret)"

  # 2. EEM manager: apic.jwks (+ clientSubjectDN) and the trusted CA, only if they differ.
  sec=$(kubectl get secret "$name-ibm-eem-manager" -n "$EEM_NAMESPACE" -o json 2>/dev/null) ||
    die "Secret $name-ibm-eem-manager not found (is the manager Running?)"
  jq -r '.data["ca.crt"]' <<<"$sec" | base64 -d > "$WORK/eem-ca.crt"
  jq -r '.data["tls.crt"]' <<<"$sec" | base64 -d > "$WORK/eem-client.crt"
  jq -r '.data["tls.key"]' <<<"$sec" | base64 -d > "$WORK/eem-client.key"
  grep -q 'BEGIN CERTIFICATE' "$WORK/eem-ca.crt" || die "Secret $name-ibm-eem-manager has no ca.crt"
  dn=""
  if [ "$EEM_MTLS" = "true" ]; then
    command -v openssl >/dev/null || die "openssl is required for EEM mTLS"
    dn=${EEM_CLIENT_SUBJECT_DN:-$(openssl x509 -in "$WORK/eem-client.crt" -noout -subject -nameopt RFC2253 | sed 's/^subject=//')}
  fi
  want=$(jq -cn --arg j "$jwks" --arg d "$dn" '{jwks:{endpoint:$j}} + (if $d != "" then {clientSubjectDN:$d} else {} end)')
  cur=$(jq -c '.spec.manager.apic // {} | {jwks, clientSubjectDN} | with_entries(select(.value != null))' <<<"$eem")
  patch=$(jq -c --argjson w "$want" '
    (.spec.manager.tls.trustedCertificates // []) as $t
    | {spec:{manager:{
        apic: ($w + (if $w | has("clientSubjectDN") then {} else {clientSubjectDN:null} end)),
        tls: ((.spec.manager.tls // {}) + {trustedCertificates:
          ($t + (if any($t[]; .secretName == "apim-cpd") then [] else [{secretName:"apim-cpd", certificate:"ca.crt"}] end))})}}}' <<<"$eem")
  if [ "$cur" = "$want" ] && jq -e 'any(.spec.manager.tls.trustedCertificates[]?; .secretName == "apim-cpd")' <<<"$eem" >/dev/null; then
    info "present: manager $name apic settings -> up to date"
  else
    info "manager $name: apic.jwks${dn:+ + clientSubjectDN} + trusted CA apim-cpd -> patching"
    gen0=$(kubectl get statefulset "$name-ibm-eem-manager" -n "$EEM_NAMESPACE" -o jsonpath='{.metadata.generation}' 2>/dev/null || true)
    kubectl patch eventendpointmanagements.events.ibm.com "$name" -n "$EEM_NAMESPACE" --type merge -p "$patch" >/dev/null
    eem_wait_rollout "$name" "$gen0"
  fi
  eem_wait_running "$name"
  info "JWKS:    $jwks"
  [ -n "$dn" ] && info "mTLS:    clientSubjectDN $dn"

  # 3. Endpoints: management = the manager's "apic" route; API invocation = gateway route host:443.
  mgmt_ep=$(kubectl get eventendpointmanagements.events.ibm.com "$name" -n "$EEM_NAMESPACE" -o json |
    jq -r '.status.endpoints[]? | select(.name == "apic") | .uri' | sed 's:/*$::')
  if [ -z "$mgmt_ep" ]; then
    mgmt_ep=$(route_host "$EEM_NAMESPACE" "$name-ibm-eem-apic")
    [ -n "$mgmt_ep" ] && mgmt_ep="https://$mgmt_ep"
  fi
  [ -n "$mgmt_ep" ] || die "No 'apic' endpoint on manager $name yet (route $name-ibm-eem-apic). Re-run once it exists."
  wait_tls "$mgmt_ep"
  # The gateway's own status endpoint (route <gw>-ibm-egw-rt), else that route's host.
  gw_host=$(jq -r '.status.endpoints[]? | select(.name == "external-route-https") | .uri' <<<"$egw" | sed -E 's#^https?://##; s#/.*$##; s#:443$##')
  [ -n "$gw_host" ] || gw_host=$(route_host "$EEM_NAMESPACE" "$gw_name-ibm-egw-rt")
  [ -n "$gw_host" ] || die "No external endpoint (route $gw_name-ibm-egw-rt) for EventGateway $gw_name"

  # 4. Cloud Manager: truststore, [keystore], TLS client profile.
  ts_url=$(upsert /orgs/admin/truststores "eem-truststore-$EEM_SERVICE_NAME" "$(jq -n --arg n "eem-truststore-$EEM_SERVICE_NAME" \
    --rawfile pem "$WORK/eem-ca.crt" '{name:$n, title:$n, summary:"Event Endpoint Management CA", truststore:$pem}')")
  ks_url=""
  if [ "$EEM_MTLS" = "true" ]; then
    ks_url=$(upsert /orgs/admin/keystores "eem-keystore-$EEM_SERVICE_NAME" "$(jq -n --arg n "eem-keystore-$EEM_SERVICE_NAME" \
      --rawfile pem <(cat "$WORK/eem-client.crt" "$WORK/eem-client.key") '{name:$n, title:$n, summary:"Event Endpoint Management manager certificate", keystore:$pem}')")
  fi
  tsp="eem-client-profile-$EEM_SERVICE_NAME"
  tls_url=$(upsert /orgs/admin/tls-client-profiles "$tsp" "$(jq -n --arg n "$tsp" --arg t "$ts_url" --arg k "$ks_url" '
    {name:$n, title:$n, version:"1.0.0", truststore_url:$t, insecure_server_connections:true,
     server_name_indication:true, protocols:["tls_v1.2","tls_v1.3"]}
    + (if $k != "" then {keystore_url:$k} else {} end)')")

  # 5. Event Gateway Service.
  integ=$(api_get /cloud/integrations/gateway-service/event-gateway | jq -r '.url // empty')
  [ -n "$integ" ] || die "This API Connect has no event-gateway integration (GET /cloud/integrations/gateway-service/event-gateway)"
  body=$(jq -n --arg n "$EEM_SERVICE_NAME" --arg i "$integ" --arg e "$mgmt_ep" --arg b "$gw_host:443" \
    --arg t "$tls_url" --arg s "$(profile_url tls-server-profiles tls-server-profile-default)" '
    {name:$n, title:$n, gateway_service_type:"event-gateway", integration_url:$i,
     endpoint:$e, api_endpoint_base:$b, tls_client_profile_url:$t,
     visibility:{type:"public"}, sni:[{host:"*", tls_server_profile_url:$s}]}')
  # API Connect contacts EEM while registering; just after a restart it can still
  # fail ("error communicating with the gateways subsystem"), so retry a while.
  for i in 1 2 3 4 5 6 7 8; do
    (upsert "$AZ_PATH/gateway-services" "$EEM_SERVICE_NAME" "$body" >/dev/null) && break
    [ "$i" = 8 ] && die "Registering $EEM_SERVICE_NAME failed 8 times (see above)"
    info "retrying in 30s ($i/8)"
    sleep 30
  done
  info "management: $mgmt_ep"
  info "API base:   $gw_host:443"
  info "TLS:        $tsp${ks_url:+ (mTLS)}"
}

for s in $STEPS; do
  case $s in
    mail | analytics | gateway | portal | nanogateway | fedapim | eventgateway) "step_$s" ;;
    *) die "Unknown step '$s' (steps: $STEPS_ALL fedapim eventgateway)" ;;
  esac
done

log "Done. Check Cloud Manager > Topology: $(endpoint "$MGMT" admin)"
