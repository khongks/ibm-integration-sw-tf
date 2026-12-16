# api-connect/fedapim-post-install

OpenTofu/Terraform module that connects **Federated API Management** (FAM) to API Connect. It sets the Cloud Manager **API control plane** settings (`api_cp_setting` in the cloud settings), so API Connect management reports its APIs, heartbeats and metrics to the `FederatedAPIManagementCluster`.

| Setting | Value |
|---|---|
| `enabled` | `true` (variable `enabled`) |
| `authenticationType` | `mTLS` |
| `endpoint` | FAM `adminEndpoint`, with TLS client profile `control-plane-api-admin-client-default` |
| `ui_endpoint` | FAM `uiEndpoint` |
| `heartbeat_interval`, `metrics_sync_interval` | 60 s each (variables) |
| `apic_runtime_id`, `apic_runtime_name` | kept, so the default is the cloud id and name. `runtime_name` sets the name. |

`control-plane-api-admin-client-default` is predefined in the admin org. Its certificate is `<mgmt>-federatedapimanagement-admin-client` (`CN=federatedapimanagement-admin-client`), which is the subject the FAM admin endpoint accepts (`spec.adminClientSubjectDN`).

It runs the `fedapim` step of [../modules/post-install/configure-apic.sh](../modules/post-install/configure-apic.sh), so it shares the login and helpers with [../post-install](../post-install/README.md). Endpoints come from the CRs in `namespace`. The step compares the current settings and only updates what changed. Destroy leaves the settings in place; set `enabled = false` and apply to switch the connection off.

## Prerequisites

- `management` and `fedapim` installed and `Running` (with `analytics` in `federated_api_management_mode`).
- On the machine running tofu: bash, kubectl (logged in), curl, jq.
- The Cloud Manager admin password. The admin secret keeps the **initial** one, so set `admin_password` once it was changed at first login.

## Run it

```bash
cd api-connect/fedapim-post-install
cp terraform.tfvars.example terraform.tfvars   # edit
export TF_VAR_admin_password='...'             # or put it in terraform.tfvars
tofu init && tofu apply
```

From the 16.2.1 root or ../ instead (runs after the subsystems and post-install, with post-install's admin password):

```hcl
api_connect = {
  install_fedapim_post_install = true
  fedapim_post_install         = { heartbeat_interval = 60, metrics_sync_interval = 60 }
}
```

## IBM SaaS API Control Plane (apikey)

For a FAM in this cluster (the default, `authentication_type = "mTLS"`) there is no instance id or API key: the client certificate authenticates. For the IBM SaaS API Control Plane:

```hcl
authentication_type = "apikey"
endpoint            = "https://<control-plane-host>"
ui_endpoint         = "https://<control-plane-ui-host>" # default: endpoint
instance_id         = "<SaaS service instance id>"
# export TF_VAR_api_key=...
```

API Connect exchanges the API key for a token at `https://account-iam.platform.saas.ibm.com/api/2.0/services/<instance_id>/apikeys/token`. Both values come from your SaaS subscription. The TLS client profile defaults to `tls-client-profile-default`. The API key can't be read back, so in this mode the settings are always sent when the step runs.

Without tofu: `../modules/post-install/configure-apic.sh fedapim` (with `APIC_ADMIN_PASSWORD` set).

## Verifying

- Cloud Manager > Settings > API Control Plane (or Federated API Management) shows the endpoint as enabled.
- In the FAM UI (`tofu output -json` of ../fedapim, `uiEndpoint`), this API Connect appears as a runtime once the first heartbeat arrives.
