# cp-foundational-services

OpenTofu/Terraform module that installs **IBM Cloud Pak foundational services 4.19** (`ibm-common-service-operator`, CASE `ibm-cp-common-services` 4.19.4) on OpenShift. It installs the operator **only if it isn't already running** in the target namespace. It is part of the IBM Integration Software 16.2.1 stack.

It uses the **simple topology**: the operator and its services share one namespace (default `ibm-common-services`). This is the same as IBM's `setup_tenant.sh --operator-namespace <ns>` without `--services-namespace`.

It does the following, in order:

0. Runs the checks:
   - cert-manager must be running. If it isn't, the plan fails with "apply ../cert-manager first".
   - If an `ibm-common-service-operator` CSV already exists in the namespace (or in `openshift-operators`), **steps 1–4 are skipped** and that operator is reused.
1. Applies the `opencloud-operators` CatalogSource from the CASE and waits for it to be `READY`. If the CatalogSource already exists and this module didn't create it, it is reused as is, because another Cloud Pak may depend on it.
2. Creates the namespace, unless it exists. Creates the OperatorGroup (OwnNamespace), unless the namespace already has one.
3. Creates the Subscription `ibm-common-service-operator` (channel `v4.19`) and waits for the CSV to reach `Succeeded`.
4. Sets four fields on the `common-service` CR that the operator creates, using server-side apply: `license.accept`, `operatorNamespace`, `servicesNamespace` and `size`. The operator installs **ODLM** (`ibm-odlm`) only after the license is accepted. The module then waits for the CR to reach `Succeeded`.
5. Optionally creates an **OperandRequest** for foundational services operands (for example `ibm-im-operator`) and waits for it to be `Running`.

```
 cert-manager running? ── no ──▶ plan fails: apply ../cert-manager first
          │ yes
 CS operator in namespace? ── yes ──▶ reuse it ─────────────────────────────┐
          │ no                                                              │
 1. CatalogSource → 2. Namespace/OG → 3. Subscription → 4. CommonService ──┤
                                                                            ▼
                                                    5. OperandRequest (optional)
```

## Prerequisites

- OpenShift with cluster-admin access and a logged-in kubeconfig.
- **cert-manager**: apply [../cert-manager](../cert-manager/) first.
- `tofu` or `terraform` (>= 1.5), plus `kubectl` and `bash`.
- Outbound access to `raw.githubusercontent.com` from where you run apply, and to `icr.io` from the cluster. No entitlement key is needed, because the operator and catalog images are public (`icr.io/cpopen`).
- Optional: IBM License Service ([../lic-service](../lic-service/)), which foundational services 4.x installs separately.

## Quick start

```bash
cd cp-foundational-services
cp terraform.tfvars.example terraform.tfvars
tofu init
tofu plan
tofu apply
```

A fresh install usually takes 5–10 minutes: the catalog, the CS operator, then ODLM.

## Configuration

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig used by the provider **and** the check/wait scripts. |
| `operator_install` | `auto` | `auto` installs only if no CS operator serves the namespace. `always` installs regardless, but refuses to adopt an `ibm-common-service-operator` Subscription it didn't create. `never` only checks. |
| `require_cert_manager` | `true` | Fails the plan if cert-manager isn't running. |
| `catalog_sources_url` | CASE `4.19.4` | `ibm-cp-common-services` CASE `catalog-sources.yaml`. |
| `catalog_source_name` | `opencloud-operators` | CatalogSource name. Must match the YAML. |
| `namespace` | `ibm-common-services` | Operator and services namespace. |
| `create_operator_group` | `true` | Skipped anyway if the namespace already has an OperatorGroup. |
| `channel` | `v4.19` | Must match the CASE version. |
| `install_plan_approval` | `Automatic` | Also used by the operator for the ODLM Subscription. |
| `license_accept` | `true` | Must be `true`. Without it, ODLM is never installed. |
| `size` | `starterset` | `starterset`, `starter`, `small`, `medium` or `large`. |
| `operands` | `[]` | Operands to request from ODLM, for example `["ibm-im-operator"]`. |
| `operand_request_name` | `common-service-tf` | OperandRequest name. |
| `catalog_wait_retries` / `csv_wait_retries` / `common_service_wait_retries` / `operand_wait_retries` | `20` / `20` / `40` / `40` | Number of polls (15 s for the catalog, 30 s for the rest). |

### Operands

Cloud Paks (for example Platform UI in CP4I) create their own OperandRequests, so `operands` is empty by default. To list what the registry offers after the first apply:

```bash
oc get operandregistry common-service -n ibm-common-services -o jsonpath='{.spec.operators[*].name}'
```

### Reuse and ownership

Everything this module creates is labelled `ibm-integration-tf/owner=cp-foundational-services`. It never adopts, and so never deletes, a CatalogSource, namespace, OperatorGroup or Subscription that it didn't create. When it reuses an existing operator, it doesn't change that operator's `common-service` CR either. Foundational services 4.x allows several tenants per cluster, and the `other_instances` output lists the operators found in other namespaces.

## Outputs

| Output | Description |
|---|---|
| `namespace` | Foundational services namespace. |
| `operator_installed` | `true` if this module installed or manages the operator. `false` if it was reused. |
| `existing_operator_csvs` | CS operator CSVs found in the namespace at plan time. |
| `other_instances` | CS operator CSVs in other namespaces. |
| `catalog_source` | CatalogSource name, and whether this module manages it. |
| `operand_request` | OperandRequest name, or `null`. |

## Verifying

```bash
oc get csv -n ibm-common-services                    # ibm-common-service-operator + operand-deployment-lifecycle-manager
oc get commonservice common-service -n ibm-common-services -o jsonpath='{.status.phase}'   # Succeeded
oc get operandrequest -n ibm-common-services
```

## Troubleshooting

**The ODLM Subscription (`operand-deployment-lifecycle-manager-app`) is stuck, or the CommonService never reaches `Succeeded`**

The license on `common-service` isn't accepted. This is what happens if the operator is installed without this module, as in the earlier api-connect run. This module sets it in step 4. You can check it with:

```bash
oc get commonservice common-service -n ibm-common-services -o jsonpath='{.spec.license}'
```

**The CSV wait times out**

```bash
oc get sub ibm-common-service-operator -n ibm-common-services -o yaml   # status.conditions
oc get installplan -n ibm-common-services
```

The usual causes are a `channel` the catalog doesn't offer, `Manual` approval, or a second OperatorGroup in the namespace.

## Uninstall

```bash
tofu destroy
```

This applies only if this module installed the operator. It deletes the OperandRequest and waits for ODLM to remove the operands. Then it deletes the `common-service` CR, the Subscription, the ODLM Subscription the operator created, the operator and ODLM CSVs, the OperandRegistry/OperandConfig, the OperatorGroup, the namespace (if this module created it) and the CatalogSource (if this module created it). CRDs and cluster-wide objects are kept. For a full cleanup, use IBM's `uninstall_tenant.sh` from the CASE (`inventory/ibmCommonServiceOperatorSetup/installer_scripts/cp3pt0-deployment/`).

Uninstall the Cloud Paks that use foundational services first. A reused operator is left untouched.
