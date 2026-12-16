# api-connect/devportal

OpenTofu/Terraform module that creates the **Developer Portal subsystem** (`DevPortalCluster`) of IBM API Connect 12.1.1.4 in the shared single namespace. It installs the operators only if they aren't already on the cluster. See [../README.md](../README.md) for how the api-connect modules fit together.

It does the following, in order:

1. Checks cert-manager and the existing operators, then installs whatever is missing through [../modules/operators](../modules/operators/): CatalogSources, namespace, `ibm-entitlement-key`, OperatorGroup and Subscriptions. It waits until every operator is running.
2. At plan time, checks that `AnalyticsCluster/<analytics_name>` exists with `devPortalMode: true`.
3. Creates the admin secret (random unless `admin_password` is set) and the `PORTAL_SERVER_CONFIG_ENCRYPTION_KEY` secret. Both are created before the CR, so the operator doesn't generate a password that persists in the database. The key is never rotated by later applies.
4. Creates the `DevPortalCluster` CR (`analyticsRef`, `isStandalone`) and waits for `Ready=True`.
5. Outputs the portal UI and admin URLs.
Docs: <https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-developer-portal-subsystem>

## Prerequisites

- OpenShift with cluster-admin access, a logged-in kubeconfig, and `kubectl`, `bash` and `tofu` (>= 1.5).
- cert-manager Operator for Red Hat OpenShift.
- `../analytics` applied, with `devportal_mode = true`.

## Quick start

```bash
cd api-connect/devportal
cp terraform.tfvars.example terraform.tfvars   # then edit it
export TF_VAR_entitlement_key="<your-entitlement-key>"   # only if ibm-entitlement-key doesn't exist yet

tofu init
tofu plan      # shows which operators get installed and which are reused
tofu apply
tofu output endpoints
```

## Variables

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig for the providers and the check/wait scripts. |
| `entitlement_key` | `""` | Needed only if `ibm-entitlement-key` doesn't exist in the namespace. |
| `namespace` | `apic` | The single namespace. Use the same value in every api-connect module. |
| `create_namespace` | `true` | Create the namespace if it's missing. A namespace this module didn't create is never touched. |
| `operators` | `{}` | Operator settings (`install` auto/always/never, catalog URLs, channels, approval). See [variables.tf](variables.tf). |
| `instance_name` | `devportal` | CR name. |
| `apic_version` | `12.1.1.4` | `spec.version`. |
| `profile` | `n1xc2.m4` | Deployment profile. Allowed: n1xc2.m4, n2xc2.m4. |
| `license` | `L-JPYS-XJV9ZL` | License ID. `L-JPYS-XJV9ZL` = IBM Integration Software API Calls 16.2.1, `L-PXLC-N7T9RW` = API Connect Enterprise 12.1.1. |
| `license_use` | `nonproduction` | `production` or `nonproduction`. |
| `license_metric` | `null` | Optional metric (for example `VIRTUAL_PROCESSOR_CORE`). |
| `cp4i` | `false` | `apiconnect-operator/cp4i` annotation. |
| `spec_overrides` | `{}` | Extra top-level spec fields (explicit endpoints, `customCertificates`, `template`, and so on). |
| `wait_retries` | | Number of 30 s polls for `Ready=True`. |
| `admin_password` | `null` | Portal admin password. `null` generates one. |
| `is_standalone` | `false` | `true` registers the portal with several instances and needs manual Control Plane settings. |
| `analytics_name` / `analytics_namespace` | `analytics` / same namespace | The `AnalyticsCluster` to reference. |

## Outputs

| Output | Description |
|---|---|
| `operators_installed` | Per operator: `true` if this module installed and manages it, `false` if an existing one was reused. |
| `endpoints` | `status.endpoints` as name => URL. |
| `devportal_ui_url` | Portal UI URL. |
| `admin_password` | Portal admin password (`tofu output -raw admin_password`). |

## Verifying

```bash
oc get devportalclusters -n apic
oc describe devportalclusters devportal -n apic     # status.conditions
oc get routes -n apic
```

## Uninstall

```bash
tofu destroy
```

This deletes the CR and waits for its finalizer, then removes whatever this module created. If it installed the operators (`operators_installed`), destroy it after the other api-connect modules.
