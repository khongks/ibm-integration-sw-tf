# datapower

OpenTofu/Terraform module that deploys an **IBM DataPower Gateway** (`DataPowerService`, `datapower.ibm.com/v1beta3`) on OpenShift, with its configuration from [config/](config/), as part of the IBM Integration Software 16.2.1 stack.

**The operator install is skipped when a DataPower operator already watches the namespace.** API Connect installs one (namespace-scoped, in its namespace), so in that namespace this module only adds the gateway.

It does the following, in order:

0. **Checks:**
   - Is there a `datapower-operator.*` CSV in the namespace? That's either a namespace-scoped operator there, or OLM's copy of a cluster-scoped one. If so, **steps 1–3 are skipped**, and step 3 only waits for that CSV to be `Succeeded`.
   - Other DataPower operators (namespace-scoped elsewhere, like API Connect's in `apic`). A cluster-scoped install would clash with them in OLM, so that combination is stopped with an error.
1. Applies the CASE CatalogSource `ibm-datapower-operator-catalog` and waits for `READY`. API Connect uses the same CatalogSource, so it's left in place on destroy.
2. Creates the namespace, the `ibm-entitlement-key` pull secret and an OwnNamespace OperatorGroup. Each one that already exists is reused.
3. Creates the Subscription `datapower-operator` (channel `v1.18-sc2`) and waits for CSV `datapower-operator.v1.18.8`.
4. Creates:
   - the admin password Secret `<instance>-admin-credentials` (key `password`);
   - one ConfigMap per domain from `config_dir`;
   - the `DataPowerService`, then waits for the StatefulSet rollout and `Ready`.
5. Creates a Service `<instance>` (the operator creates only a headless one) and a Route `<instance>-<name>` for each entry in `routes`.

## Configuration (`config_dir`, default [./config](config/))

| File | Domain | ConfigMap key |
|---|---|---|
| `config/auto-startup.cfg` (any top-level `*.cfg`) | `default` | `auto-startup.cfg` |
| `config/<domain>/<domain>.cfg` | `<domain>` | `<domain>.cfg` |

The ConfigMap names include a hash of their content (`<instance>-<domain>-cfg-<hash>`). A change to any `.cfg` file therefore changes the `DataPowerService`, and the operator restarts the pods to load it. The included config:
- `auto-startup.cfg` turns on the Web GUI (`web-mgmt`, port 9090).
- `hello-world/hello-world.cfg` is a multi-protocol gateway `rest-proxy` on HTTP port 8000 that proxies to a mock REST API.

Only `.cfg` files are loaded. For files under `local:///` (GatewayScript, XSLT), use `service_overrides` with `domains[].dpApp.local` ConfigMaps.

## Routes (`routes`)

| Name | Port | Termination | |
|---|---|---|---|
| `webgui` | 9090 | passthrough | Web GUI, user `admin` (`tofu output -raw admin_password`) |
| `rest-mgmt` | 5554 | passthrough | REST management interface |
| `rest-proxy` | 8000 | edge | The hello-world handler: `curl $(tofu output -json urls \| jq -r '."rest-proxy"')` |

`passthrough`: DataPower serves TLS. `edge`: plain HTTP in DataPower, with TLS at the router. `none`: plain HTTP.

## Versions and license

| Operator (CASE) | `channel` | `version_channel` | `license` | `license_use` |
|---|---|---|---|---|
| 1.18.8 (default) | `v1.18-sc2` | `11.0-sc2` (or a fixed level such as `11.0.0.3R`) | `L-MBWD-G64ATA` | `production`, `nonproduction`, `developers` |
| | | | `L-PDSS-XG3B9H` | `developers-limited` |

These are from IBM's *DataPower Operator 1.18 → Licenses* page.

## Usage

```bash
cd datapower
cp terraform.tfvars.example terraform.tfvars
export TF_VAR_entitlement_key="<your-key>"   # only if this module creates the namespace's pull secret
tofu init && tofu apply
tofu output webgui_url
tofu output -raw admin_password
```

To use API Connect's operator, set `namespace = "apic"` (nothing is installed, only the gateway). Leave it as `datapower` for a separate namespace; that gets a second, namespace-scoped operator.

From the 16.2.1 root: `install_datapower = true` and `datapower = { ... }` with any variable below. Namespace selection:
- With `install_api_connect`, the namespace defaults to API Connect's. It then reuses that operator (`operator_install = "never"`, waiting for API Connect's operators) and its pull secret.
- Otherwise it defaults to `datapower` (`operator_scope = "cluster"`) or the Platform UI namespace.

## Main variables

| Variable | Default | |
|---|---|---|
| `namespace` | `datapower` | |
| `operator_namespace` | null | null = namespace-scoped; `openshift-operators` = cluster-scoped (not alongside API Connect's) |
| `operator_install` | `auto` | `auto` skips if an operator watches the namespace; `always`; `never` |
| `instance_name` | `dp-gateway` | DataPowerService, Service, Route and ConfigMap prefix |
| `replicas` / `resources` | 1 / 1 CPU, 4Gi | |
| `admin_password` | generated | Applied when the pods are created |
| `config_dir` | `./config` | `""` = no configuration |
| `routes` | webgui, rest-mgmt, rest-proxy | `{}` = no Service or Routes |
| `service_overrides` | `{}` | Extra spec fields, merged last |

## Outputs

`webgui_url`, `urls` (per route), `admin_password` (sensitive), `domains`, `operator_installed`, `existing_operators`, `ready`.

## Uninstall

`tofu destroy` deletes:
- the Routes and Service;
- the DataPowerService (waiting for its finalizer);
- the ConfigMaps and Secret;
- the operator, the OperatorGroup and the namespace, if this module created them.

The CatalogSource and the CRDs stay, since API Connect's DataPower operator uses them.
