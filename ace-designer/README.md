# ace-designer

OpenTofu/Terraform module that creates an **App Connect Designer** (`DesignerAuthoring`) instance on OpenShift. It installs the **IBM App Connect operator** only if the operator isn't already there. It is part of the IBM Integration Software 16.2.1 (CP4I) stack.

It does the following, in order:

0. Checks for an `ibm-appconnect.*` CSV in the namespace or in `openshift-operators`. If one exists (for example, from `../ace-dashboard`), **steps 1–3 are skipped** and that operator is reused.
1. Fetches the `ibm-appconnect` CASE `catalog-sources.yaml` and applies the CatalogSource to `openshift-marketplace`, then waits for it to be `READY`.
2. Creates the namespace, the `ibm-entitlement-key` pull secret and (optionally) an OperatorGroup.
3. Creates the OLM Subscription `ibm-appconnect` and waits for the installed CSV to reach `Succeeded`. If the operator was reused, it only checks that the existing CSV is `Succeeded`.
4. Creates the `DesignerAuthoring` CR (`appconnect.ibm.com/v1beta1`) and waits for it to be `Ready`.
5. Reads the Designer's status and outputs its UI URL.

```
 operator already there?  ── no ──▶  1. CatalogSource → 2. Namespace/secret/OG → 3. Subscription ─┐
          │                                                                                     │
          └──────── yes (reuse it, e.g. from ../ace-dashboard) ─────────────────────────────────┤
                                                                                                ▼
                                                                    4. DesignerAuthoring → 5. UI URL
```

## Prerequisites

- OpenShift cluster with cluster-admin access, and a kubeconfig that is logged in (`oc login ...`).
- `tofu` (>= 1.5) or `terraform` (>= 1.5), plus `kubectl` and `bash` on the machine that runs plan/apply. The operator check (step 0) and the wait steps are local `kubectl` scripts.
- An IBM Entitlement Key from <https://myibm.ibm.com/products-services/containerlibrary>. You don't need one when an existing operator is reused and `ibm-entitlement-key` already exists in the namespace.
- A StorageClass for CouchDB if `storage_type = "persistent-claim"`. ReadWriteOnce block storage such as `ocs-storagecluster-ceph-rbd` works.
- Outbound access from where you run apply to `raw.githubusercontent.com` (only needed when installing the operator), and from the cluster to `icr.io` and `cp.icr.io`.

## Quick start

```bash
cd ace-designer
cp terraform.tfvars.example terraform.tfvars   # then edit it
export TF_VAR_entitlement_key="<your-entitlement-key>"

tofu init
tofu plan     # no Subscription in the plan = the existing operator is reused
tofu apply
```

`terraform.tfvars` is loaded automatically, so `-var-file` isn't needed. Keep the entitlement key in the environment variable and out of the file.

To reuse the operator from `ace-dashboard`, use the same `namespace` (default `ace`). A first install that includes the operator usually takes 10–20 minutes. With a reused operator it's mostly the Designer wait.

## Configuration

### Reusing an existing operator

With `operator_install = "auto"` (the default), the module looks for an `ibm-appconnect.*` CSV in `namespace` and in `openshift-operators`:

| Found? | What the module does |
|---|---|
| No | Installs the operator just as `ace-dashboard` does (CatalogSource, namespace, secret, OperatorGroup, Subscription). |
| Yes, installed by this module | Keeps managing it. Its Subscription is labelled `ibm-integration-tf/owner=ace-designer`, so the decision doesn't flip on the next plan. |
| Yes, installed by something else | Skips the CatalogSource, namespace, OperatorGroup and Subscription. Reuses `ibm-entitlement-key` if it exists, and creates it only if it's missing. Nothing it didn't create is changed or deleted. |

Set `operator_install = "always"` or `"never"` to override the check. For example, use `"never"` if the operator runs cluster-wide in a namespace other than `openshift-operators` and copied CSVs are turned off.

### Choosing versions

When this module installs the operator, the CASE version in `catalog_sources_url` sets which operator version gets installed. These four settings must agree with each other:

| CASE (`catalog_sources_url`) | `channel` | `ace_version`  | `license`       |
|------------------------------|-----------|----------------|-----------------|
| `.../ibm-appconnect/13.5.0/...` | `v13.5` | `13.0.8.2-r1` | `L-RJGW-BUAA2R` |
| `.../ibm-appconnect/13.6.0/...` | `v13.6` | `13.0.9.0-r1` | `L-RJGW-BUAA2R` |
| `.../ibm-appconnect/13.7.0/...` | `v13.7` | `13.0.9.1-r1` | `L-FKNW-4ZEBCP` |

When an existing operator is reused, `ace_version` and `license` must be ones that operator supports. Check its version with `oc get csv -n ace | grep appconnect`.

References:
- [Licensing reference for the App Connect operator](https://www.ibm.com/docs/en/app-connect/13.0?topic=resources-licensing-reference-app-connect-operator)
- [CASE versions on GitHub](https://github.com/IBM/cloud-pak/tree/master/repo/case/ibm-appconnect)

### Choosing `license_use`

This works the same way as for the Dashboard:

| `license_use` | What it needs |
|---|---|
| `AppConnectEnterpriseNonProduction` / `AppConnectEnterpriseProduction` | Nothing else. Designer runs standalone. |
| `CloudPakForIntegrationNonProduction` / `CloudPakForIntegrationProduction` | A **Platform UI** (`PlatformNavigator`) instance and its Keycloak. The IBM Integration operator must also **watch this namespace**. Otherwise Designer stays `Pending`. |

### Variables

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig used by the providers **and** the wait scripts. |
| `entitlement_key` | `""` | IBM Entitlement Key. Set it with `TF_VAR_entitlement_key`. Required unless the secret already exists and the operator is reused. |
| `catalog_sources_url` | CASE `13.6.0` | ibm-appconnect CASE `catalog-sources.yaml` URL. Used only when installing the operator. |
| `catalog_source_name` | `null` | Overrides the CatalogSource name. By default it's read from the YAML. |
| `catalog_wait_retries` | `20` | Number of 15 s polls for the CatalogSource to become `READY`. |
| `namespace` | `ace` | Namespace for Designer (and for the operator, if this module installs it). |
| `create_namespace` | `true` | Manage the namespace (only when installing the operator). An existing one is adopted. |
| `create_operator_group` | `true` | Set to `false` if the namespace already has an OperatorGroup (only when installing the operator). |
| `operator_install` | `auto` | `auto`, `always` or `never`. See [Reusing an existing operator](#reusing-an-existing-operator). |
| `channel` | `v13.6` | OLM channel. Must match the CASE version. |
| `install_plan_approval` | `Automatic` | `Automatic` or `Manual`. |
| `csv_wait_retries` | `40` | Number of 30 s polls for the operator CSV to reach `Succeeded`. |
| `instance_name` | `ace-designer` | DesignerAuthoring CR name. |
| `ace_version` | `13.0.9.0-r1` | Designer version. Must be supported by the operator and match the license. |
| `replicas` | `1` | 1 for dev, 3 for HA. |
| `license_accept` | `true` | Must be `true`. |
| `license` | `L-RJGW-BUAA2R` | License ID. See the version table above. |
| `license_use` | `AppConnectEnterpriseNonProduction` | Standalone by default. The 16.2.1 root module (platform mode) sets `CloudPakForIntegrationNonProduction`. See [Choosing `license_use`](#choosing-license_use). |
| `designer_flows_operation_mode` | `local` | `local` (API flows, local connectors), `all` (also event-driven flows; needs a SwitchServer) or `disabled`. |
| `enable_mapping_assist` | `false` | Turns on AI mapping assist. |
| `enable_integration_keycloak` | `null` (automatic) | Uses the Platform UI Keycloak for authentication and authorization. Automatic: on when `license_use` is `CloudPakForIntegration*` and Platform UI is on the cluster, which the App Connect webhook requires. Always written explicitly. |
| `storage_type` | `persistent-claim` | CouchDB storage: `persistent-claim` or `ephemeral`. |
| `storage_class` | `ocs-storagecluster-ceph-rbd` | StorageClass for the CouchDB PVC (RWO is fine). |
| `storage_size` | `10Gi` | CouchDB PVC size. |
| `designer_wait_retries` | `40` | Number of 30 s polls for Designer to become `Ready`. |

### Example profiles

**Next to ace-dashboard, reusing its operator**

```hcl
namespace = "ace"   # same as ace-dashboard
```

**Dev, standalone ACE, no persistent storage**

```hcl
license_use  = "AppConnectEnterpriseNonProduction"
storage_type = "ephemeral"
```

**On CP4I with Platform UI and Keycloak**

```hcl
license_use                 = "CloudPakForIntegrationProduction"
enable_integration_keycloak = true
replicas                    = 3
```

## Outputs

| Output | Description |
|---|---|
| `namespace` | Namespace Designer is installed in. |
| `designer_name` | DesignerAuthoring CR name. |
| `operator_installed` | `true` if this module installed or manages the operator, `false` if an existing one was reused. |
| `existing_operator_csvs` | `ibm-appconnect` CSVs found at plan time. |
| `catalog_source_name` | CatalogSource used by the Subscription. `null` when the operator was reused. |
| `designer_ui_url` | Designer UI URL from the CR status (`status.uiUrl`, or the first HTTPS endpoint). |
| `endpoints` | All endpoints reported by the DesignerAuthoring. |

```bash
tofu output operator_installed
open "$(tofu output -raw designer_ui_url)"   # macOS: open in browser
```

## Verifying

```bash
oc get csv -n ace | grep appconnect
oc get designerauthorings.appconnect.ibm.com -n ace
oc describe designerauthorings.appconnect.ibm.com ace-designer -n ace   # see status.conditions
```

## Troubleshooting

**Designer stuck in `Pending` with a `CloudPakForIntegration*` license**

This has the same cause and fix as for the Dashboard (see `../ace-dashboard/README.md`). Either switch to an `AppConnectEnterprise*` license with `enable_integration_keycloak = false`, or install Platform UI and make the CP4I operator watch the namespace.

**CSV wait times out with `CSV = <pending>` while reusing an operator**

The existing operator doesn't serve this namespace. Use the namespace it watches (for example the `ace-dashboard` namespace), or set `operator_install = "always"`.

**CSV wait times out while installing the operator**

```bash
oc get sub ibm-appconnect -n ace -o yaml        # look at status.conditions
oc get installplan -n ace
```

The usual causes are a `channel` that the catalog doesn't provide, `install_plan_approval = "Manual"` with no one approving the InstallPlan, or a second OperatorGroup in the namespace.

**Pods stuck in `ImagePullBackOff`**

The entitlement key is missing or wrong. Check `oc get secret ibm-entitlement-key -n ace`.

**CouchDB PVC stuck in `Pending`**

The StorageClass doesn't exist. Check with `oc get sc`.

## Uninstall

```bash
tofu destroy
```

The DesignerAuthoring CR is deleted first, and destroy waits for the operator to remove its finalizer. If this module installed the operator, its Subscription, OperatorGroup, secret, namespace and CatalogSource are removed as well, in the same way as `ace-dashboard`. Deleting the namespace also removes the CouchDB PVC (**the stored flows are lost**). A reused operator and its namespace are left in place.
