# asset-repository

OpenTofu/Terraform module that installs **IBM Automation assets** (the `AssetRepository`, formerly "Asset Repository") for **CP4I 16.2.1** on OpenShift. The module:

1. Applies the `ibm-integration-asset-repository` CASE CatalogSource and waits for it to be `READY`.
2. Optionally creates the namespace, the `ibm-entitlement-key` pull secret and an OperatorGroup.
3. Subscribes to the `ibm-integration-asset-repository` operator and waits for its CSV to reach `Succeeded`.
4. Creates the `AssetRepository` CR (`integration.ibm.com/v1beta1`) and waits until it's Ready.

Every Kubernetes object is applied the way `kubectl apply` does it, so objects that already exist are adopted rather than failing with "already exists", for example after the state file has been lost.

## Versions (CP4I 16.2.1)

| CASE | Operator channel | Instance version | License |
|---|---|---|---|
| `ibm-integration-asset-repository` **2.1.4** | **`v2.1`** | **4.4.4** (`spec.version: 4.4`) | **`L-VCNK-GTT2F3`** (or `L-DPTV-SYNAFJ`) |

These come from the CP4I 16.2.1 "Operator and instance versions" table and the CASE 2.1.4 sample CR. The CASE also ships a matching Platform UI sample: `PlatformNavigator` version `16.2.1`, license `L-JTPV-KYG8TF`.

## Prerequisites

- **Platform UI (PlatformNavigator) in the same namespace.** Automation assets is reached and authenticated through Platform UI. The module checks for an instance and stops early if there isn't one (`require_platform_ui`). For CP4I 16.2.1, Platform UI is operator channel **`v9.0`**, instance **16.2.1.2**.
- **Storage:**
  - asset data: **file** storage with **ReadWriteMany (RWX)**, e.g. `ocs-storagecluster-cephfs`
  - CouchDB: **block** storage with **ReadWriteOnce (RWO)**, e.g. `ocs-storagecluster-ceph-rbd`
- **amd64 worker nodes.** Automation assets is amd64-only.
- **An `ibm-entitlement-key` pull secret** in the namespace. Set `TF_VAR_entitlement_key` and the module creates it.
- `tofu` or `terraform` (>= 1.5), and `kubectl` and `bash`.

## Quick start

```bash
cd asset-repository
cp terraform.tfvars.example terraform.tfvars   # adjust if needed
export TF_VAR_entitlement_key="<your-key>"      # only if the secret isn't in the namespace yet
tofu init
tofu apply
tofu output ui_url
```

## Configuration

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig for the providers and the wait scripts. |
| `namespace` | `integration` | Namespace for the operator and the instance. Use the Platform UI namespace. |
| `create_namespace` | `true` | Manage the namespace. Set to `false` if another module owns it (for example `../platform-ui`). |
| `create_operator_group` | `true` | Create an OperatorGroup. Set to `false` if the namespace already has one (OLM allows only one). |
| `require_platform_ui` | `true` | Fail early unless a PlatformNavigator exists in the namespace. |
| `entitlement_key` | `null` | If set, creates or updates the `ibm-entitlement-key` secret. |
| `catalog_sources_url` | CASE 2.1.4 (amd64) | CASE catalog source YAML. |
| `catalog_source_name` | `null` | Overrides the CatalogSource name. By default it's read from the YAML. |
| `channel` | `v2.1` | OLM channel. |
| `install_plan_approval` | `Automatic` | `Automatic` or `Manual`. |
| `instance_name` | `assets` | AssetRepository CR name. |
| `ar_version` | `4.4` | `spec.version`. |
| `license` | `L-VCNK-GTT2F3` | License ID: `L-VCNK-GTT2F3` or `L-DPTV-SYNAFJ` (16.2.1); the webhook also accepts the 16.2.0 IDs `L-VEMB-RABZSN` and `L-UHEB-WGGTYF`. |
| `asset_data_storage_class` / `_size` | `ocs-storagecluster-cephfs` / operator default | Asset data volume (RWX file). |
| `couch_storage_class` / `_size` | `ocs-storagecluster-ceph-rbd` / operator default | CouchDB volume (RWO block). |
| `catalog_wait_retries`, `csv_wait_retries`, `ar_wait_retries` | `20`, `40`, `40` | Wait loops: 15 s, 30 s and 30 s polls. |

### This cluster

The `integration` namespace and its OperatorGroup `integration-og` belong to `../platform-ui`, so `terraform.tfvars.example` sets:

```hcl
namespace             = "integration"
create_namespace      = false
create_operator_group = false
```

`integration-og` targets only `integration`, which is what this operator needs, so the Automation assets operator joins it.

## Outputs

| Output | Description |
|---|---|
| `asset_repository` | `namespace/name` of the instance. |
| `ui_url` | Automation assets UI URL from the status. It's also reachable from Platform UI. |
| `endpoints` | All endpoints in the status. |
| `catalog_source_name` | CatalogSource used by the Subscription. |

## Verifying

```bash
oc get catalogsource ibm-integration-asset-repository-catalog -n openshift-marketplace
oc get sub,csv -n integration | grep -i asset
oc get assetrepositories.integration.ibm.com -n integration
oc describe assetrepositories.integration.ibm.com assets -n integration   # see status.conditions
oc get pvc -n integration | grep -i assets
```

## Troubleshooting

**"No PlatformNavigator (Platform UI) instance in namespace …"**: deploy Platform UI 16.2.1 in that namespace first. If your setup really doesn't need it, set `require_platform_ui = false`.

**CSV wait times out**: run `oc get sub ibm-integration-asset-repository -n integration -o yaml` and check `status.conditions`. The usual causes are a channel the catalog doesn't offer, or a second OperatorGroup in the namespace.

**PVCs stay `Pending`**: the asset data class must support RWX (file storage), and the CouchDB class must be block (RWO). Check with `oc get sc`.

**Pods stuck in `ImagePullBackOff`**: `ibm-entitlement-key` is missing from the namespace. Set `TF_VAR_entitlement_key` and run apply again.

**Instance waits on Keycloak or Platform UI** (conditions mention Keycloak, `IntegrationKeycloakClient` or Cp4iServicesBinding): Platform UI and its Keycloak have to be running in the namespace, and the CP4I (Platform UI) operator has to watch it.

## Uninstall

```bash
tofu destroy
```

This deletes the AssetRepository (and waits for its finalizer), the Subscription and the CatalogSource. If `create_namespace` / `create_operator_group` are `true`, it also deletes those. **Asset data and CouchDB PVCs may be deleted along with the instance**, so export any assets you need first. The operator CSV stays installed until the namespace is removed. To remove it by hand: `oc delete csv -n integration -l operators.coreos.com/ibm-integration-asset-repository.integration`.
