# platform-ui

OpenTofu/Terraform module that installs **IBM Cloud Pak for Integration Platform UI** (`PlatformNavigator`) on OpenShift. It installs the **Platform UI operator** only if the operator isn't already there. It is part of the IBM Integration Software 16.2.1 stack.

It does the following, in order:

0. Checks that cert-manager is running, then looks for an `ibm-integration-platform-navigator.*` CSV in the namespace or in `openshift-operators`. If one exists and this module didn't install it, **steps 1–3 are skipped** and that operator is reused.
1. Fetches the CASE `catalog-sources.yaml` and applies the CatalogSource to `openshift-marketplace`, then waits for it to be `READY`.
2. Creates the namespace, the `ibm-entitlement-key` pull secret and the OperatorGroup. Each is skipped if it already exists and this module didn't create it.
3. Creates the Subscription and waits for **the CSV of the CASE version in the URL** (for example `v9.0.2`) to reach `Succeeded`. That way, during an upgrade, the old CSV doesn't count as ready.
4. Creates the `PlatformNavigator` CR and waits for condition `Ready=True`. A first install takes 20–40 minutes, because Keycloak and PostgreSQL come up first.
5. Reads the CR's status and outputs the UI URL.

## Versions

The CASE version is the operator version. These four settings must agree:

| CASE (`catalog_sources_url`) | `channel` | `integration_version` | `license` |
|---|---|---|---|
| `.../9.0.2/...` (default) | `v9.0` | `16.2.1` | `L-VCNK-GTT2F3` or `L-DPTV-SYNAFJ` |
| `.../8.3.7/...` | `v8.3-sc2` | `16.2.0` | `L-VEMB-RABZSN` or `L-UHEB-WGGTYF` |

The operator rejects any other combination. For example, operator 8.3.x doesn't accept `16.2.1`, and a 16.2.0 license isn't valid for 16.2.1. To choose between the two IDs for your entitlement, see <https://ibm.biz/integration-licenses>.

Operator 9.0.x deploys its own **Keycloak** (Red Hat build of Keycloak, from the same catalog) and its own PostgreSQL. **IBM Cloud Pak foundational services aren't needed** for Platform UI. **cert-manager is needed**, so apply [../cert-manager](../cert-manager/) first.

## Prerequisites

- OpenShift with cluster-admin access and a logged-in kubeconfig.
- cert-manager ([../cert-manager](../cert-manager/)).
- An IBM Entitlement Key (`export TF_VAR_entitlement_key=...`). It's needed when `ibm-entitlement-key` doesn't exist in the namespace, because the Platform UI and Keycloak images come from `cp.icr.io`.
- A default StorageClass. Keycloak's PostgreSQL uses it, and PlatformNavigator has no storage field.
- `tofu` or `terraform` (>= 1.5), plus `kubectl` and `bash`.

## Quick start

```bash
cd platform-ui
cp terraform.tfvars.example terraform.tfvars   # or: tofu apply -var-file=platform-ui.tfvars
export TF_VAR_entitlement_key="<your-entitlement-key>"
tofu init
tofu apply
tofu output platform_ui_url
eval "$(tofu output -raw admin_credentials_command)"   # initial admin user/password
```

## Upgrading

Point `catalog_sources_url` at a newer CASE, set `channel`, `integration_version` and `license` to match, and apply. The CatalogSource image is updated in place, OLM upgrades the operator, the module waits for the new CSV, and then it updates the CR.

## Configuration

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig used by the providers **and** the scripts. |
| `entitlement_key` | `""` | Required only if `ibm-entitlement-key` doesn't exist yet. |
| `operator_install` | `auto` | `auto`, `always` or `never`. |
| `require_cert_manager` | `true` | Fails the plan if cert-manager isn't running. |
| `catalog_sources_url` | CASE `9.0.2` | Platform UI CASE `catalog-sources.yaml`. |
| `catalog_source_name` | `null` | Overrides the CatalogSource name, which is otherwise read from the YAML. |
| `namespace` | `integration` | Operator and instance namespace. |
| `create_namespace` / `create_operator_group` | `true` | Skipped anyway when the namespace or an OperatorGroup already exists and this module didn't create it. |
| `channel` | `v9.0` | Must match the CASE. |
| `install_plan_approval` | `Automatic` | `Automatic` or `Manual`. |
| `instance_name` | `platform-navigator` | PlatformNavigator CR name. |
| `integration_version` | `16.2.1` | Must be supported by the operator. |
| `license` | `L-VCNK-GTT2F3` | See [Versions](#versions). |
| `replicas` | `3` | 1 for dev, 3 for HA. |
| `spec_overrides` | `{}` | Extra spec fields, for example `{ uiHostname = "..." }`. See `oc explain platformnavigator.spec`. |
| `catalog_wait_retries` / `csv_wait_retries` / `platform_ui_wait_retries` | `20` / `40` / `90` | Number of polls (15 s for the catalog, 30 s for the rest). |

Everything this module creates is labelled `ibm-integration-tf/owner=platform-ui`.

## Outputs

| Output | Description |
|---|---|
| `namespace`, `platform_navigator_name` | Where Platform UI runs, and the CR name. |
| `operator_installed` | `true` if this module installed or manages the operator. |
| `existing_operator_csvs` | Platform UI CSVs found at plan time. |
| `catalog_source_name` | CatalogSource used, or `null` when the operator was reused. |
| `platform_ui_url` | Platform UI URL. |
| `endpoints` | All endpoints from the CR status. |
| `admin_credentials_command` | Prints the initial `integration-admin` user and password. You must change the password at first login. |

## Troubleshooting

**"The provided version is not a version supported by this version of the operator"**

The operator is older than `integration_version`. For 16.2.1 you need CASE 9.0.x and channel `v9.0`.

**"The license ID entered is not valid"**

The license doesn't match the version. See [Versions](#versions).

**Pods stuck in `ImagePullBackOff`**

`ibm-entitlement-key` is missing or wrong. Check `oc get secret ibm-entitlement-key -n integration`.

## Uninstall

```bash
tofu destroy
```

The PlatformNavigator CR is deleted first, and destroy waits for the operator to remove its finalizer. If this module installed the operator, the Subscription, OperatorGroup, secret, namespace and CatalogSource are removed too. Deleting the namespace also deletes the Keycloak/PostgreSQL data. Uninstall the instances that use Platform UI first.
