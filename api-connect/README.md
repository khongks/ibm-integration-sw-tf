# api-connect

OpenTofu/Terraform modules that install **IBM API Connect 12.1.1.4** in a **single namespace** on OpenShift, one subsystem per module. They follow [Installing API Connect in a single namespace on OpenShift](https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=software-installing-api-connect-in-single-namespace-openshift). They are part of the IBM Integration Software 16.2.1 stack.

| Module | CR | Depends on |
|---|---|---|
| [management](management/) | `ManagementCluster` | nothing (apply first) |
| [apigateway](apigateway/) | `GatewayCluster` (DataPower API Gateway) | DataPower operator |
| [analytics](analytics/) | `AnalyticsCluster` | nothing |
| [devportal](devportal/) | `DevPortalCluster` | `analytics` with `devportal_mode = true` |
| [fedapim](fedapim/) | `FederatedAPIManagementCluster` | `analytics` with `federated_api_management_mode = true` |
| [nanogateway](nanogateway/) | `NanoGatewayCluster` (DataPower Nano Gateway) | release files, Nano operator, Valkey/Redis, wildcard routes |

## Two ways to run it

**Everything in one apply (root module).** Run it from this folder, and pick the subsystems with true/false flags:

```bash
cd api-connect
cp terraform.tfvars.example terraform.tfvars   # set install_* and the per-subsystem settings
export TF_VAR_entitlement_key="<your-entitlement-key>"
tofu init && tofu apply
tofu output endpoints
```

| Flag | Default |
|---|---|
| `install_management` | `true` |
| `install_apigateway` | `true` (also turns on the DataPower operator) |
| `install_analytics` | `true` |
| `install_devportal` | `true` |
| `install_fedapim` | `true` |
| `install_nanogateway` | `false` (needs the release files) |

- **Operators:** the root installs them once for the namespace, owned by `apic`. Each one is still skipped if it already runs on the cluster.
- **Analytics dependency:** when `install_analytics` is on, `devportal` and `fedapim` wait for it in the same apply. When it's off, they check at plan time that an existing AnalyticsCluster has their mode switched on.
- **Per-subsystem settings:** each subsystem has a settings object (`management = { profile = "n3xc4.m16" }` and so on). It takes any variable of `modules/<name>`, and omitted keys keep the module default. `apic_version`, `license`, `license_use`, `license_metric` and `cp4i` are set once at root level, and each subsystem can override them.
- **Changing your mind:** turn a flag off and apply again to remove that subsystem.

**One subsystem at a time (per-component folders).** `management/`, `apigateway/` and the rest are standalone root modules, each with its own state. They wrap the same `modules/<name>` code (see [Order](#order)).

Use **one approach per namespace**. The root module and the per-component folders keep separate state, and they would fight over the same objects.

The modules are laid out like this:

- `modules/<name>` holds each subsystem's logic, with no provider blocks, so the root module can call it with `count`.
- [modules/operators](modules/operators/) handles the operators and their namespace. It checks that cert-manager is present, then applies the CatalogSources, the namespace, the `ibm-entitlement-key` secret, the OperatorGroup and the Subscriptions for `ibm-apiconnect` (CASE 8.4.0, channel `v8.4`), `datapower-operator` (`v1.18-sc2`) and `ibm-common-service-operator` (`v4.19`). Finally it waits until each operator is running.
- [modules/subsystem](modules/subsystem/) applies one subsystem CR, waits for condition `Ready=True`, and reads `status.endpoints`.

## Operators are installed once

In the root module, `modules/operators` runs once. With the per-component folders, it runs in whichever module you apply first.

Every component module calls `modules/operators`. Each operator is installed **only if no Deployment of it exists anywhere on the cluster** (`ibm-apiconnect`, `datapower-operator`, `ibm-common-service-operator`). The check uses Deployments, not CSVs, so it also finds operators installed without OLM.

Anything a module creates is labelled `ibm-integration-tf/owner=apic-<module>`. That module keeps managing it. The other modules see it as existing and reuse it without changing or deleting it. So the first module you apply (normally `management`) owns the operators, the namespace and the pull secret.

Set `operators = { install = "always" | "never" }` to override the check. IBM allows **only one API Connect operator version per cluster**, so `always` is rarely what you want.

## Certificates: 12.1.1 simplified configuration

The CRs leave out `microServiceSecurity`, `certManagerIssuer`, issuer annotations, endpoint hosts and client subject DNs. The operator then does the following itself:

- creates the `apic-ingress-issuer` and `apic-self-signed-issuer` Issuers
- issues every certificate, using `CN=<subsystem>-<client>` subject DNs
- creates the routes from the cluster's apps domain

You don't need to apply `ingress-issuer-v1.yaml`. If you need custom certificates, add explicit fields through `spec_overrides`.

## Prerequisites

- OpenShift with cluster-admin access and a logged-in kubeconfig.
- The **cert-manager Operator for Red Hat OpenShift** (OperatorHub, channel `stable-v1`). The plan fails if it's missing.
- `tofu` or `terraform` (>= 1.5), plus `kubectl` and `bash`. The checks run at plan time, and the waits are local scripts.
- An IBM Entitlement Key (`export TF_VAR_entitlement_key=...`). Only the module that creates `ibm-entitlement-key` needs it.
- A RWO block StorageClass, for example `ocs-storagecluster-ceph-rbd`.
- For `nanogateway` only: the extracted 12.1.1.4 `release_files.zip` from IBM Fix Central. See [nanogateway/README.md](nanogateway/README.md).

## Order

```bash
export TF_VAR_entitlement_key="<your-entitlement-key>"
for m in management apigateway analytics devportal fedapim nanogateway; do
  (cd "$m" && cp -n terraform.tfvars.example terraform.tfvars && tofu init && tofu apply)
done
```

`analytics` must be Ready before `devportal` and `fedapim`. Their plan fails with "Apply ../analytics first" until it is. Each module prints its `endpoints`. Register the gateway, the nano gateway, analytics and the portal in Cloud Manager (Topology), or use post-install below.

## Post-install configuration

Set `install_post_install = true` (with `post_install = { ... }`) to configure Cloud Manager after the subsystems: SMTP mail server, and registration of analytics, the gateway, the portal and the nano gateway. See [post-install/README.md](post-install/README.md).

To connect Federated API Management (the Cloud Manager API control plane settings), set `install_fedapim_post_install = true`. It runs after every subsystem is Running and after post-install, and reuses `post_install`'s login (`admin_password`, ...) unless `fedapim_post_install` sets its own:

```hcl
install_fedapim_post_install = true
fedapim_post_install = {}   # mTLS to the FederatedAPIManagementCluster in this namespace (no credentials)

# or the IBM SaaS API Control Plane:
# fedapim_post_install = {
#   authentication_type = "apikey"
#   endpoint            = "https://<control-plane-host>"
#   instance_id         = "<SaaS service instance id>"
#   api_key             = "<SaaS API key>"   # keep it out of version control
# }
```

Or apply [fedapim-post-install](fedapim-post-install/README.md) on its own.

## Uninstall

Destroy in reverse order: `nanogateway`, `fedapim`, `devportal`, `analytics`, `apigateway`, and `management` **last**. `management` usually owns the operators and the namespace, so destroying it removes them, and that would break the other subsystems if they were still there. Check which module owns what with `tofu output operators_installed`.
