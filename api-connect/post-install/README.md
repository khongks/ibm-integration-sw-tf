# api-connect/post-install

OpenTofu/Terraform module that configures API Connect in Cloud Manager after the subsystems are installed. It runs [../modules/post-install/configure-apic.sh](../modules/post-install/configure-apic.sh), which uses the platform REST API (curl + jq, no `apic` toolkit).

| Step | What it does |
|---|---|
| `mail` | Creates the SMTP mail server and sets it, with the sender, in the cloud settings. Skipped unless `smtp.host` and `smtp.sender_email` are set. |
| `analytics` | Registers the analytics service (`aiEndpoint`). |
| `gateway` | Registers the DataPower API Gateway and links it to analytics. |
| `portal` | Registers the Developer Portal. |
| `nanogateway` | Creates a TLS server profile (self-signed, for `*.<gatewayDomain>`), then registers the Nano Gateway and links it to analytics. |
| `fedapim` | Not in the default. Connects Federated API Management (Cloud Manager API control plane settings). See [../fedapim-post-install](../fedapim-post-install/README.md). |
| `eventgateway` | Not in the default. Registers Event Endpoint Management as an Event Gateway Service (settings in `eventgateway`). Usually run from [../../event-endpoint-mgmt](../../event-endpoint-mgmt/README.md) with `apic_integration`. |

Endpoints come from the subsystem CRs in `namespace`. A subsystem that isn't installed is skipped. Each subsystem must be `Running`. The script is idempotent: it updates what already exists. It runs again when the script or the settings change, or when `rerun` changes. Destroy leaves the configuration in Cloud Manager.

## Prerequisites

- On the machine running tofu: bash, kubectl (logged in to the cluster), curl, jq, openssl.
- **Admin password.** Login uses the `<mgmt>-cli-cred` client and the `<mgmt>-admin-secret` password. That secret keeps the **initial** password and asks for a change at first login. So log in to Cloud Manager once, change the password, and set `admin_password`.

## Three ways to run it

1. **From the 16.2.1 root**, in `terraform.tfvars`:
   ```hcl
   api_connect = {
     install_post_install = true
     post_install = {
       admin_password = "..."   # or leave it out to use the admin secret
       smtp = { host = "smtp.example.com", port = 587, sender_email = "apic@example.com" }
     }
   }
   ```
2. **From ../** (the api-connect root module): `install_post_install = true` and `post_install = { ... }`.
3. **On its own**, from this folder:
   ```bash
   cp terraform.tfvars.example terraform.tfvars   # edit
   tofu init && tofu apply
   ```

Without tofu: `../modules/post-install/configure-apic.sh -c configure-apic.env [step ...]` (see [configure-apic.env.example](configure-apic.env.example)).

## Variables

| Name | Default | Description |
|---|---|---|
| `namespace` | `apic` | Namespace of the subsystems. |
| `steps` | all five | Steps to run, in order. |
| `admin_password` | admin secret | Cloud Manager admin password. |
| `smtp` | `{}` | `host`, `port` (25), `username`, `password`, `tls_client_profile`, `sender_name`, `sender_email`. |
| `service_names` | `analytics-service`, `gateway-service`, `portal-service`, `nano-gateway-service` | Names of the registered services. |
| `nano_api_endpoint_base` | `https://api.<gatewayDomain>` | Nano Gateway API invocation base. |
| `link_analytics` | `true` | Associate the gateways with analytics. |
| `rerun` | `""` | Change it to force a re-run. |
| `admin_user`, `admin_realm`, `availability_zone`, `insecure` | `admin`, `admin/default-idp-1`, `availability-zone-default`, `true` | Login and topology details. |

The Nano Gateway certificate is self-signed. To make it trusted by API consumers, replace the keystore `nano-gw-keystore-<name>` in Cloud Manager with a CA-signed one.
