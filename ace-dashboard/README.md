# ace-dashboard

OpenTofu/Terraform module that installs the **IBM App Connect operator** and creates an **App Connect Dashboard** instance on OpenShift. It is part of the IBM Integration Software 16.2.1 (CP4I) stack.

It does the following, in order:

1. Fetches the `ibm-appconnect` CASE `catalog-sources.yaml` and applies the CatalogSource to `openshift-marketplace`, then waits for it to be `READY`.
2. Creates the namespace, the `ibm-entitlement-key` pull secret and (optionally) an OperatorGroup.
3. Creates the OLM Subscription `ibm-appconnect` and waits for the installed CSV to reach `Succeeded`.
4. Creates the `Dashboard` CR (`appconnect.ibm.com/v1beta1`) and waits for it to be `Ready`.
5. Reads the Dashboard's status and outputs its UI and API URLs.

## Prerequisites

- OpenShift cluster with cluster-admin access, and a kubeconfig that is logged in (`oc login ...`).
- `tofu` (>= 1.5) or `terraform` (>= 1.5), plus `kubectl` and `bash` on the machine that runs apply. The wait steps are local shell scripts.
- An IBM Entitlement Key from <https://myibm.ibm.com/products-services/containerlibrary>.
- A **ReadWriteMany (RWX)** StorageClass if `storage_type = "persistent-claim"`, e.g. `ocs-storagecluster-cephfs` (ODF CephFS) or `ibmc-file-gold-gid` (IBM Cloud). Block classes such as `ceph-rbd` won't work.
- Outbound access from where you run apply to `raw.githubusercontent.com`, and from the cluster to `icr.io` and `cp.icr.io`.

## Quick start

```bash
cd ace-dashboard
cp terraform.tfvars.example terraform.tfvars   # then edit it
export TF_VAR_entitlement_key="<your-entitlement-key>"

tofu init
tofu plan
tofu apply
```

`terraform.tfvars` is loaded automatically, so `-var-file` isn't needed. Keep the entitlement key in the environment variable and out of the file. If you do put it in the file, don't commit the file.

A first install usually takes 10–20 minutes, most of it in the operator CSV wait and the Dashboard wait.

## Configuration

### Choosing versions

The CASE version in `catalog_sources_url` sets which operator version gets installed. These four settings must agree with each other:

| CASE (`catalog_sources_url`) | `channel` | `ace_version`  | `license`       |
|------------------------------|-----------|----------------|-----------------|
| `.../ibm-appconnect/13.5.0/...` | `v13.5` | `13.0.8.2-r1` | `L-RJGW-BUAA2R` |
| `.../ibm-appconnect/13.6.0/...` | `v13.6` | `13.0.9.0-r1` | `L-RJGW-BUAA2R` |
| `.../ibm-appconnect/13.7.0/...` | `v13.7` | `13.0.9.1-r1` | `L-FKNW-4ZEBCP` |

CP4I 16.2.1 supports channels `v13.5`, `v13.6` and `v13.7`. To see the channels the catalog offers after it has been applied:

```bash
oc get packagemanifest ibm-appconnect -n openshift-marketplace \
  -o jsonpath='{.status.channels[*].name}'
```

References:
- [Licensing reference for the App Connect operator](https://www.ibm.com/docs/en/app-connect/13.0?topic=resources-licensing-reference-app-connect-operator)
- [Adding catalog sources (CP4I 16.2.1)](https://www.ibm.com/docs/en/cloud-paks/cp-integration/16.2.1?topic=images-adding-catalog-sources-openshift-cluster)
- [CASE versions on GitHub](https://github.com/IBM/cloud-pak/tree/master/repo/case/ibm-appconnect)

### Choosing `license_use`

Your choice of `license_use` decides whether the Dashboard depends on other CP4I components:

| `license_use` | What it needs |
|---|---|
| `AppConnectEnterpriseNonProduction` / `AppConnectEnterpriseProduction` | Nothing else. The Dashboard runs standalone. |
| `CloudPakForIntegrationNonProduction` / `CloudPakForIntegrationProduction` | A **Platform UI** (`PlatformNavigator`) instance and its Keycloak. The IBM Integration operator must also **watch this namespace**. If any of these are missing, the Dashboard stays `Pending` (see [Troubleshooting](#troubleshooting)). |

Pick the value that matches your entitlement. `NonProduction` / `Production` on their own are MQ values, and the ACE operator rejects them. The variable validation catches this.

### Variables

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig used by the providers **and** the wait scripts. |
| `entitlement_key` | none (required) | IBM Entitlement Key. Set it with `TF_VAR_entitlement_key`. |
| `catalog_sources_url` | CASE `13.6.0` | ibm-appconnect CASE `catalog-sources.yaml` URL. |
| `catalog_source_name` | `null` | Overrides the CatalogSource name. By default it's read from the YAML. |
| `catalog_wait_retries` | `20` | Number of 15 s polls for the CatalogSource to become `READY`. |
| `namespace` | `ace` | Namespace for the operator and the Dashboard. |
| `create_namespace` | `true` | Manage the namespace. An existing one is adopted, not recreated. Set to `false` to leave the namespace alone (it must exist, and destroy won't delete it). |
| `create_operator_group` | `true` | Set to `false` if the namespace already has an OperatorGroup (OLM allows only one). |
| `channel` | `v13.6` | OLM channel. Must match the CASE version. |
| `install_plan_approval` | `Automatic` | `Automatic` or `Manual`. |
| `csv_wait_retries` | `40` | Number of 30 s polls for the operator CSV to reach `Succeeded`. |
| `instance_name` | `ace-dashboard` | Dashboard CR name. |
| `ace_version` | `13.0.9.0-r1` | Dashboard version. Must be supported by the operator and match the license. |
| `replicas` | `1` | 1 for dev, 3 for HA (needs RWX storage). |
| `license_accept` | `true` | Must be `true`. |
| `license` | `L-RJGW-BUAA2R` | License ID. See the version table above. |
| `license_use` | `AppConnectEnterpriseNonProduction` | Standalone by default. The 16.2.1 root module (platform mode) sets `CloudPakForIntegrationNonProduction`. See [Choosing `license_use`](#choosing-license_use). |
| `enable_api` | `true` | Turns on the Dashboard REST API (for CI/CD BAR uploads). |
| `enable_integration_keycloak` | `null` (automatic) | Uses the Platform UI Keycloak for authentication and authorization. Automatic: on when `license_use` is `CloudPakForIntegration*` and Platform UI is on the cluster, which the App Connect webhook requires. The module always writes `integrationKeycloak.enabled` explicitly. |
| `storage_type` | `persistent-claim` | `persistent-claim`, `ephemeral` or `none`. |
| `storage_class` | `ocs-storagecluster-cephfs` | RWX StorageClass, used only for `persistent-claim`. |
| `storage_size` | `5Gi` | PVC size, used only for `persistent-claim`. |
| `dashboard_wait_retries` | `40` | Number of 30 s polls for the Dashboard to become `Ready`. |

### Example profiles

**Dev, standalone ACE, no persistent storage**

```hcl
license_use  = "AppConnectEnterpriseNonProduction"
storage_type = "ephemeral"
replicas     = 1
```

**HA on CP4I with Platform UI and Keycloak**

Platform UI must already be installed, and the CP4I operator must watch `namespace`.

```hcl
license_use                 = "CloudPakForIntegrationProduction"
enable_integration_keycloak = true
replicas                    = 3
storage_type                = "persistent-claim"
storage_class               = "ocs-storagecluster-cephfs"
storage_size                = "10Gi"
```

**Sharing a namespace that already has an OperatorGroup**

```hcl
namespace             = "integration"
create_operator_group = false
```

## Outputs

| Output | Description |
|---|---|
| `namespace` | Namespace the Dashboard is installed in. |
| `dashboard_name` | Dashboard CR name. |
| `catalog_source_name` | CatalogSource used by the Subscription. |
| `dashboard_ui_url` | Dashboard UI URL, read from the CR's `status.adminUiUrl` after it reaches Ready. |
| `dashboard_api_url` | Dashboard REST API base URL (`status.adminApiUrl`). `null` when `enable_api = false`. |

During `plan` the URLs show as `(known after apply)`. They're filled in once the apply finishes:

```bash
tofu output dashboard_ui_url
open "$(tofu output -raw dashboard_ui_url)"   # macOS: open in browser
```

## Verifying

```bash
oc get catalogsource appconnect-operator-catalogsource -n openshift-marketplace
oc get sub,installplan,csv -n ace
oc get dashboards.appconnect.ibm.com -n ace
oc describe dashboards.appconnect.ibm.com ace-dashboard -n ace   # see status.conditions
```

## Troubleshooting

**`oc get subscription` returns `subscriptions.apps.open-cluster-management.io ... not found`**

On clusters managed by ACM (and on some with other IBM or Postgres operators), several API groups define a resource called `subscriptions`. A bare `subscription` can resolve to the wrong one. Use `oc get sub` (the OLM short name) or the full name `subscriptions.operators.coreos.com`. The wait scripts already do this.

**Dashboard stuck in `Pending`: "Waiting for the IntegrationKeycloakClient ..." / "a Platform UI instance is required when using a CloudPakForIntegration license"**

The Dashboard uses a `CloudPakForIntegration*` license, but the CP4I integration it needs isn't there. Do one of these:

- Switch to standalone: set `license_use = "AppConnectEnterpriseNonProduction"` (or `...Production`), keep `enable_integration_keycloak = false` (the module writes `spec.authentication/authorization.integrationKeycloak.enabled: false`), and run `tofu apply` again. Changing the license alone is not enough. Then delete the leftover client:
  `oc delete integrationkeycloakclients.keycloak.integration.ibm.com -n ace --all`
- Or complete the CP4I setup: create a Platform UI instance (see the `platform-ui` module), and make the IBM Cloud Pak for Integration operator watch this namespace. To do that, add the namespace to its OperatorGroup, install the operator cluster-wide, or deploy ACE into the CP4I namespace with `create_operator_group = false`.

**CSV wait times out**

```bash
oc get sub ibm-appconnect -n ace -o yaml        # look at status.conditions
oc get installplan -n ace
oc get packagemanifest ibm-appconnect -n openshift-marketplace -o jsonpath='{.status.channels[*].name}'
```

The usual causes are a `channel` that the catalog doesn't provide, `install_plan_approval = "Manual"` with no one approving the InstallPlan, or a second OperatorGroup in the namespace.

**Pods stuck in `ImagePullBackOff`**

The entitlement key is missing or wrong. Check `oc get secret ibm-entitlement-key -n ace`. Set `TF_VAR_entitlement_key` and apply again.

**PVC stuck in `Pending`**

The StorageClass doesn't support RWX or doesn't exist. Check with `oc get sc`.

**State file lost or deleted: `namespaces "ace" already exists`**

All Kubernetes objects in this module (namespace, pull secret, OperatorGroup, Subscription, Dashboard, CatalogSource) use `kubectl_manifest`, which works like `kubectl apply`. After state loss, `tofu apply` adopts the existing objects instead of failing. The plan will say "will be created" for them, but on apply they are patched in place, not duplicated. The wait steps run again and pass straight away. If you want this module to leave an existing namespace alone, set `create_namespace = false`.

**Apply interrupted (Ctrl+C) during a wait**

Run `tofu apply` again. Resources that already exist are kept, and only the wait step runs again. If the state lock is left behind, use `tofu force-unlock <id>`, but only after confirming that no other apply is running.

## Uninstall

```bash
tofu destroy
```

The Dashboard CR is deleted first, and destroy waits for the operator to remove its finalizer. Then the Subscription, OperatorGroup, secret and namespace are removed (the namespace only if `create_namespace = true`). Deleting the namespace also removes the operator CSV and the Dashboard PVC (**the stored BAR files are lost**). The CatalogSource in `openshift-marketplace` is removed too.
