#!/bin/bash
# Prints a Dashboard API access token, or nothing when the Dashboard doesn't
# use Keycloak. With --json, prints {"token":"..."} for the external data source.
#
# The token comes from POST <api>/api/v1/tokens (Basic auth, a Keycloak user
# with the dashboard-admin role). Credentials: DASH_USER / DASH_PASSWORD, or
# the username/password keys of the Secret DASH_SECRET_NAMESPACE/DASH_SECRET_NAME.
#
# Environment: DASHBOARD_API, DASH_KEYCLOAK (true|false), CURL_INSECURE (-k|""),
#              KUBECONFIG, DASH_USER, DASH_PASSWORD, DASH_SECRET_NAMESPACE,
#              DASH_SECRET_NAME
set -euo pipefail

emit() {
  if [ "${1:-}" = "--json" ]; then printf '{"token":"%s"}' "$2"; else printf '%s' "$2"; fi
}

if [ "${DASH_KEYCLOAK:-false}" != "true" ]; then
  emit "${1:-}" ""
  exit 0
fi

U="${DASH_USER:-}"
P="${DASH_PASSWORD:-}"
if [ -z "$U" ] && [ -n "${DASH_SECRET_NAME:-}" ]; then
  U=$(kubectl get secret "$DASH_SECRET_NAME" -n "$DASH_SECRET_NAMESPACE" -o jsonpath='{.data.username}' 2>/dev/null | base64 -d || true)
  P=$(kubectl get secret "$DASH_SECRET_NAME" -n "$DASH_SECRET_NAMESPACE" -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)
fi
if [ -z "$U" ] || [ -z "$P" ]; then
  echo "The Dashboard uses Keycloak, so the BAR upload needs a Keycloak user with the dashboard-admin role." >&2
  echo "Set dashboard_api_username and dashboard_api_password (or dashboard_api_credentials_secret)." >&2
  exit 1
fi

TOKEN=""
RESP=""
# Documented as /api/v1/tokens; some releases use /api/v1/token.
for p in tokens token; do
  RESP=$(curl -sS ${CURL_INSECURE:-} -X POST "$DASHBOARD_API/api/v1/$p" -u "$U:$P" -H 'Accept: application/json' || true)
  TOKEN=$(printf '%s' "$RESP" | sed -n 's/.*"accessToken"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  [ -n "$TOKEN" ] && break
done

if [ -z "$TOKEN" ]; then
  echo "Could not get a Dashboard API token for user '$U' from $DASHBOARD_API/api/v1/tokens." >&2
  echo "Response: ${RESP:0:300}" >&2
  echo "The user needs the dashboard-admin role. If it is the Platform UI admin with its initial" >&2
  echo "temporary password, log in to Platform UI once, change the password, and set" >&2
  echo "dashboard_api_username / dashboard_api_password." >&2
  exit 1
fi

emit "${1:-}" "$TOKEN"
