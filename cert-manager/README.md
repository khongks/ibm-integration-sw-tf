# cert-manager

OpenTofu/Terraform module that installs the **cert-manager Operator for Red Hat OpenShift** from `redhat-operators`. It installs it **only if cert-manager isn't already running** on the cluster. It is a prerequisite for API Connect, IBM Cloud Pak foundational services and the other modules of the IBM Integration Software 16.2.1 stack.

It does the following, in order:

0. Checks whether cert-manager is running. That means a Red Hat (`cert-manager-operator.*`) or IBM (`ibm-cert-manager-operator.*`) CSV anywhere, or a `cert-manager-webhook` Deployment in any namespace, which also catches Helm installs. If cert-manager is running, **steps 1–3 are skipped**.
1. Creates the `cert-manager-operator` namespace, unless it already exists.
2. Creates an OperatorGroup (OwnNamespace), unless the namespace already has one.
3. Creates the Subscription `openshift-cert-manager-operator` (channel `stable-v1`) and waits for the CSV to reach `Succeeded`.
4. Waits for `cert-manager`, `cert-manager-webhook` and `cert-manager-cainjector` in the `cert-manager` namespace to be Available. If cert-manager was reused, it only checks the webhook.
5. Optionally creates a self-signed ClusterIssuer.

Only one cert-manager may run per cluster, so an existing one is always reused and never changed.

## Quick start

```bash
cd cert-manager
cp terraform.tfvars.example terraform.tfvars
tofu init
tofu plan      # "Plan: 1 to add" (only the readiness check) = existing cert-manager reused
tofu apply
```

No entitlement key is needed: the operator and its images come from Red Hat.

## Configuration

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig used by the provider **and** the check/wait scripts. |
| `operator_install` | `auto` | `auto` installs only if cert-manager isn't running. `always` installs regardless, but refuses to adopt an `openshift-cert-manager-operator` Subscription it didn't create. `never` only runs the check. |
| `operator_namespace` | `cert-manager-operator` | Operator namespace. cert-manager itself always runs in `cert-manager`. |
| `create_operator_group` | `true` | Skipped anyway if the namespace already has an OperatorGroup. |
| `catalog_source` | `redhat-operators` | CatalogSource in `openshift-marketplace`. |
| `channel` | `stable-v1` | `stable-v1` follows the latest 1.x. `stable-v1.<minor>` (e.g. `stable-v1.18`) pins a minor version. |
| `install_plan_approval` | `Automatic` | `Automatic` or `Manual`. |
| `create_cluster_issuer` | `false` | Creates a self-signed ClusterIssuer. |
| `cluster_issuer_name` | `selfsigned-cluster-issuer` | Its name. If a ClusterIssuer with that name already exists and this module didn't create it, it is left alone. |
| `csv_wait_retries` | `20` | Number of 30 s polls for the CSV. |
| `operand_wait_retries` | `40` | Number of 15 s polls for the cert-manager Deployments. |

The module never adopts, and so never deletes, a namespace, OperatorGroup, Subscription or ClusterIssuer that it didn't create. Everything it creates is labelled `ibm-integration-tf/owner=cert-manager`.

## Outputs

| Output | Description |
|---|---|
| `operator_installed` | `true` if this module installed or manages the operator. `false` if an existing cert-manager was reused. |
| `existing_cert_manager` | What the check found: CSVs, the webhook namespace and whether the CRDs exist. |
| `operator_namespace` | Operator namespace, or `null` when reused. |
| `cert_manager_namespace` | Where cert-manager runs. |
| `cluster_issuer` | Self-signed ClusterIssuer name, or `null`. |

## Verifying

```bash
oc get csv -n cert-manager-operator
oc get deploy -n cert-manager
oc get clusterissuer
```

## Uninstall

```bash
tofu destroy
```

This applies only if this module installed the operator. It removes the ClusterIssuer, the Subscription, the operator CSV, the cert-manager Deployments, the OperatorGroup and the namespace. The **cert-manager CRDs are kept**, because deleting them deletes every Certificate and Issuer on the cluster. Uninstall the components that use cert-manager (API Connect, foundational services, ...) first.

To remove the CRDs as well, once nothing uses them:

```bash
oc delete crd -l app.kubernetes.io/instance=cert-manager
```

A reused cert-manager is left untouched.
