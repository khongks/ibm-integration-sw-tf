# api-connect/fedapim

OpenTofu/Terraform module that creates the **Federated API Management subsystem** (`FederatedAPIManagementCluster`) of IBM API Connect 12.1.1.4 in the shared single namespace. It installs the operators only if they aren't already on the cluster. See [../README.md](../README.md) for how the api-connect modules fit together.

It does the following, in order:

1. Checks cert-manager and the existing operators, then installs whatever is missing through [../modules/operators](../modules/operators/): CatalogSources, namespace, `ibm-entitlement-key`, OperatorGroup and Subscriptions. It waits until every operator is running.
2. At plan time, checks that `AnalyticsCluster/<analytics_name>` exists with `federatedAPIManagementMode: true`.
3. Creates the `FederatedAPIManagementCluster` CR (`analyticsRef`) and waits for `Ready=True`.
4. Outputs the UI endpoint, and the admin endpoint that runtimes use over mTLS.
Docs: <https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-federated-api-management-subsystem>

## Prerequisites

- OpenShift with cluster-admin access, a logged-in kubeconfig, and `kubectl`, `bash` and `tofu` (>= 1.5).
- cert-manager Operator for Red Hat OpenShift.
- `../analytics` applied, with `federated_api_management_mode = true`.

## Quick start

```bash
cd api-connect/fedapim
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
| `instance_name` | `fam` | CR name. |
| `apic_version` | `12.1.1.4` | `spec.version`. |
| `profile` | `n1xc3.m4` | Deployment profile. Allowed: n1xc3.m4, n2xc3.m4. |
| `license` | `L-JPYS-XJV9ZL` | License ID. `L-JPYS-XJV9ZL` = IBM Integration Software API Calls 16.2.1, `L-PXLC-N7T9RW` = API Connect Enterprise 12.1.1. |
| `license_use` | `nonproduction` | `production` or `nonproduction`. |
| `license_metric` | `null` | Optional metric (for example `VIRTUAL_PROCESSOR_CORE`). |
| `cp4i` | `false` | `apiconnect-operator/cp4i` annotation. |
| `spec_overrides` | `{}` | Extra top-level spec fields (explicit endpoints, `customCertificates`, `template`, and so on). |
| `wait_retries` | | Number of 30 s polls for `Ready=True`. |
| `analytics_name` / `analytics_namespace` | `analytics` / same namespace | The `AnalyticsCluster` to reference. |

## Outputs

| Output | Description |
|---|---|
| `operators_installed` | Per operator: `true` if this module installed and manages it, `false` if an existing one was reused. |
| `endpoints` | `status.endpoints` as name => URL. |


## Verifying

```bash
oc get federatedapimanagementclusters -n apic
oc describe federatedapimanagementclusters fam -n apic     # status.conditions
oc get routes -n apic
```

## Uninstall

```bash
tofu destroy
```

This deletes the CR and waits for its finalizer, then removes whatever this module created. If it installed the operators (`operators_installed`), destroy it after the other api-connect modules.
