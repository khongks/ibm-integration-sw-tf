# event-endpoint-mgmt

OpenTofu/Terraform module that installs **IBM Event Endpoint Management** (EEM) on OpenShift, as part of the IBM Integration Software 16.2.1 stack:

- the **EEM operator** (`ibm-eventendpointmanagement`), only if it isn't already there;
- an **EventEndpointManagement** manager (`events.ibm.com/v1beta1`): the catalog where Kafka topics are described, published and subscribed to;
- optionally an **EventGateway** that registers with the manager. Kafka clients use it to reach the published topics.

It does the following, in order:

0. **Checks:**
   - cert-manager is running (the operator creates its certificates with it).
   - The Platform UI Keycloak CRD (`integrationkeycloakclients.keycloak.integration.ibm.com`), which decides the login.
   - `storage_class` exists (for `storage_type = "persistent-claim"`).
   - Whether an `ibm-eventendpointmanagement.*` CSV already exists. If one exists and this module didn't install it, **steps 1–3 are skipped**.
1. Applies the CASE CatalogSource `ibm-eventendpointmanagement-catalog` and waits for it to be `READY`.
2. Creates the namespace, the `ibm-entitlement-key` pull secret and the OperatorGroup. Each one that already exists is reused.
3. Creates the Subscription `ibm-eventendpointmanagement` (channel `v11.9`) and waits for CSV `ibm-eventendpointmanagement.v11.9.1`.
4. Creates the `EventEndpointManagement` CR and waits for phase `Running`.
5. Optional (`install_gateway`): creates the `EventGateway` CR with label `events.ibm.com/manager: <instance_name>`, so the operator registers it with the manager (no API key), and waits for `Running`.

The specs follow the operator's own examples (`alm-examples` in the 11.9.1 bundle).

## Versions

| CASE (`catalog_sources_url`) | `channel` | `license` | `license_use` |
|---|---|---|---|
| `ibm-eventendpointmanagement/11.9.1` (default) | `v11.9` | `L-VCNK-GTT2F3` (IBM Integration Software 16.2.1) | `CloudPakForIntegration{NonProduction,Production,Development}` |

For standalone Event Automation, use `license = "L-CYBH-K48BZQ"` with `EventAutomation*`.

## Login (`auth_type`)

| `auth_type` | Users |
|---|---|
| `INTEGRATION_KEYCLOAK` | Platform UI Keycloak. Default when Platform UI is installed and `license_use` is `CloudPakForIntegration*`. The IBM Integration operator must watch this namespace (cluster scope, or the Platform UI namespace). |
| `LOCAL` | Users and roles in the secrets `<instance>-ibm-eem-user-credentials` and `<instance>-ibm-eem-user-roles`, which you fill in after the install. Default without Platform UI. |
| `OIDC` | Your own provider: `oidc = { site, secretName, clientIDKey, clientSecretKey, discovery = true }`. |

With Keycloak, give users the EEM roles in the Platform UI Keycloak before they log in (IBM docs: *Managing access* for Event Endpoint Management).

## Usage

```bash
cd event-endpoint-mgmt
cp terraform.tfvars.example terraform.tfvars
export TF_VAR_entitlement_key="<your-key>"   # if ibm-entitlement-key isn't in the namespace
tofu init && tofu apply
tofu output ui_url
```

From the 16.2.1 root instead: `install_event_endpoint_mgmt = true` and `event_endpoint_mgmt = { ... }` with any variable below. It installs after cert-manager and Platform UI, in namespace `eem` (`operator_scope = "cluster"`) or the Platform UI namespace (`"namespace"`), and sets `auth_type = "INTEGRATION_KEYCLOAK"` when Platform UI is installed.

## API Connect integration (optional post-install)

`apic_integration = { enabled = true }` registers this Event Manager in API Connect as an **Event Gateway Service**, after the manager and gateway are Running. It follows IBM's *Configure an Event Manager as an Event Gateway Service*, and runs the `eventgateway` step of [../api-connect/modules/post-install/configure-apic.sh](../api-connect/modules/post-install/configure-apic.sh), so the Cloud Manager login is the same as API Connect's post-install.

| Where | What |
|---|---|
| EEM namespace | Secret `apim-cpd` with the API Connect ingress CA (`*-ingress-ca` in `apic_namespace`; it signs the platform API) |
| EventEndpointManagement | `spec.manager.apic.jwks.endpoint` = the ManagementCluster `jwksUrl`; `spec.manager.tls.trustedCertificates` += `apim-cpd`; with `mtls`, `apic.clientSubjectDN` = the subject of `<instance>-ibm-eem-manager` |
| Cloud Manager | Truststore `eem-truststore-<service>` (EEM CA); with `mtls`, keystore `eem-keystore-<service>` (EEM manager certificate); TLS client profile `eem-client-profile-<service>` (insecure server connections allowed, as documented) |
| Cloud Manager topology | Event Gateway Service `event-gateway-service`: endpoint = the manager's `apic` route, API invocation endpoint = `<gateway route host>:443`, TLS server profile `tls-server-profile-default` |

```hcl
apic_integration = {
  enabled        = true
  apic_namespace = "apic"
  admin_password = "..."   # Cloud Manager admin; null = the initial password in <mgmt>-admin-secret
  # mtls         = true    # also require mTLS from API Connect (JWT is always on)
  # service_name = "event-gateway-service"
}
```

From the 16.2.1 root (`event_endpoint_mgmt = { apic_integration = { enabled = true } }`), `apic_namespace` and `admin_password` default to `api_connect.namespace` and `api_connect.post_install.admin_password`, and the step runs after API Connect and its post-install.

The manager CR is changed with `kubectl patch` (fields this module doesn't set), so later applies keep it. Every object is created or updated only when it differs. Destroy leaves the registration in place: delete the gateway service in Cloud Manager, and `spec.manager.apic` from the CR, to undo it.

## Main variables

| Variable | Default | |
|---|---|---|
| `namespace` | `eem` | Manager and gateway |
| `operator_namespace` | null | null = namespace-scoped; `openshift-operators` = cluster-scoped |
| `instance_name` | `eem` | EventEndpointManagement CR |
| `auth_type` | null (auto) | See above |
| `storage_type` / `storage_class` / `storage_size` | `persistent-claim` / `ocs-storagecluster-ceph-rbd` / operator default (500Mi) | Manager data |
| `install_gateway` | true | EventGateway, registered with the manager |
| `gateway_name` / `gateway_group` / `gateway_id` | `eem-gw` / `egw-group` / `egw-1` | |
| `gateway_max_kafka_brokers` | operator default (20) | One route per broker |
| `manager_overrides` / `gateway_overrides` | `{}` | Extra spec fields, e.g. `manager_overrides = { apic = {...} }` for API Connect integration |

## Outputs

`ui_url`, `gateway_management_url` (where gateways register), `endpoints`, `gateway_endpoints` (Kafka clients use the gateway's bootstrap route), `auth_type`, `operator_installed`.

## Uninstall

`tofu destroy` deletes the gateway, then the manager (waiting for their finalizers), then the operator, the OperatorGroup and the namespace if this module created them. The CRDs stay. With `storage_type = "persistent-claim"`, the operator keeps the PVC unless `manager_overrides = { storage = { ..., deleteClaim = true } }`.
