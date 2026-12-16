# api-connect/nanogateway

OpenTofu/Terraform module that creates the **DataPower Nano Gateway subsystem** (`NanoGatewayCluster`) of IBM API Connect 12.1.1.4 in the shared single namespace. See [../README.md](../README.md) for how the api-connect modules fit together.

It does the following, in order:

0. At plan time, checks the cluster:
   - Gateway API CRDs are present (built in from OCP 4.19).
   - Wildcard routes are allowed on the default IngressController.
   - Whether `datapower-nano-operator` and `valkey-operator` Deployments already exist.
   - The required release files are there.
1. Installs any missing API Connect operators through [../modules/operators](../modules/operators/).
2. Unless one already runs: applies `ibm-nanogw-crds.yaml` (server-side) and `ibm-nanogw.yaml` from the release files. It substitutes `REPLACE-DOCKER-REGISTRY` and `DEFAULT_IMAGE_PULL_SECRET`, puts the operator in `nano_operator_namespace`, and creates the pull secret there.
3. Deploys a standalone Valkey, unless you set `redis_hosts`:
   - the Valkey CRDs and operator (unless one already runs)
   - the restricted SCC for the `default` service account
   - `valkey-secret`, with a random password
   - `valkey-tls`, issued by cert-manager instead of `setup-valkey-self-signed-tls.sh`
   - the `valkey_standalone_cr.yaml` CR, with PVC retention set to `Retain`
4. Creates the `NanoGatewayCluster` CR (`gatewayDomain`, `redis`, `imageRegistry`) and waits for `Ready=True` (7/7, or 8/8 with analytics).

CRDs from the release files are applied with `kubectl apply --server-side` and are **never deleted** on destroy, because they're cluster-wide and may be shared.

Docs: <https://www.ibm.com/docs/en/api-connect/software/12.1.1?topic=namespace-installing-datapower-nano-gateway-subsystem>

## Prerequisites

- Everything in [../README.md](../README.md#prerequisites).
- **Release files.** Download the API Connect **12.1.1.4** `release_files.zip` from IBM Fix Central, extract it, and set `release_files_dir` to that folder. The module reads only the files it needs: `ibm-nanogw-crds.yaml`, `ibm-nanogw.yaml`, `valkey-crds.yaml`, `valkey-operator.yaml` and `valkey_standalone_cr.yaml`.
- **Wildcard routes.** These are a cluster-wide change. Either enable them yourself, or set `enable_wildcard_routes = true`:
  ```bash
  oc -n openshift-ingress-operator patch ingresscontroller/default --type=merge \
    -p '{"spec":{"routeAdmission":{"wildcardPolicy":"WildcardsAllowed"}}}'
  ```
- OCP < 4.19 only: `oc apply -f <helper_files>/gateway-api-experimental-install-v1.4.1.yaml`.

## Quick start

```bash
cd api-connect/nanogateway
cp terraform.tfvars.example terraform.tfvars   # set release_files_dir
export TF_VAR_entitlement_key="<your-entitlement-key>"   # needed for the pull secret in datapower-nano-system

tofu init
tofu plan
tofu apply
tofu output endpoints
```

## Variables (besides the common ones in [variables.tf](variables.tf))

| Variable | Default | Description |
|---|---|---|
| `instance_name` | `ngw` | CR name. |
| `profile` | `n1xc2.m4` | The only supported profile. |
| `image_registry` | `cp.icr.io/cp/apic` | `spec.imageRegistry`. |
| `gateway_domain` | `nanogw.<apps domain>` | Wildcard domain for API invocation. |
| `enable_wildcard_routes` | `false` | Patch the IngressController if wildcards aren't allowed yet. |
| `release_files_dir` | `./release_files` | Extracted 12.1.1.4 release files. |
| `nano_image_registry` | `cp.icr.io/cp/datapower` | Substituted for `REPLACE-DOCKER-REGISTRY`. |
| `nano_operator_install` / `valkey_operator_install` | `auto` | `auto` (skip if the Deployment exists anywhere), `always` or `never`. |
| `nano_operator_namespace` | `datapower-nano-system` | Namespace for the Nano Gateway operator. |
| `redis_hosts` | `[]` | Your own Redis 7+. If empty, Valkey is deployed. |
| `redis_port` | `6379` | Redis port. |
| `redis_credential_secret` / `redis_tls_secret` | `valkey-secret` / `valkey-tls` | Secret names (`username`/`password` and `ca.crt`/`tls.crt`/`tls.key`). |
| `valkey_storage_size` | `null` | Set it (for example `10Gi`) to turn on Valkey persistence. |
| `storage_class` | `null` | StorageClass for the Valkey PVC (RWO; NFS and local storage aren't supported). |

## Outputs

| Output | Description |
|---|---|
| `operators_installed` | Per operator, including `datapower_nano` and `valkey`: installed here or reused. |
| `gateway_domain` | The wildcard domain. |
| `redis_hosts` | The Redis hosts the gateway uses. |
| `endpoints` | `status.endpoints` (name => URL). Register the management endpoint in Cloud Manager. |

## Verifying

```bash
oc get nanogatewaycluster -n apic                 # READY 7/7, STATUS Running
oc get pods -n apic -l app.kubernetes.io/instance=ngw
oc get routes -n apic | grep nanogw               # WILDCARD column shows Subdomain
oc get pod valkey-0 -n apic
```

## Uninstall

`tofu destroy` deletes the NanoGatewayCluster, Valkey and the operators this module installed. The CRDs stay. The Valkey PVC is kept (`whenDeleted: Retain`). If you change the Valkey credentials or TLS later, restart the `valkey` StatefulSet and the `ngw-nanogw-gateway-proxy` deployment.
