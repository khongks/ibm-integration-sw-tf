# IBM Integration Software 16.2.1: root module

One `tofu apply` installs the IBM Integration Software 16.2.1 stack on OpenShift. It calls the sibling folders as submodules and installs them in dependency order. Modules that don't depend on each other install in parallel.

```
cert-manager --+--> Platform UI --+--> Automation assets
               |                  +--> ACE Dashboard --> ACE Designer --> ACE runtime --+
               +--> MQ -----------------------------------------------------------------+--> e2e monitoring
               +--> foundational services --> API Connect
               +--> (Platform UI) --> Event Endpoint Management
```

| # | Module | Folder | Toggle | Default |
|---|---|---|---|---|
| 1 | cert-manager | [cert-manager](cert-manager/) | `install_cert_manager` | on |
| 2 | Foundational services | [cp-foundational-services](cp-foundational-services/) | `install_foundational_services` | off |
| 3 | Platform UI | [platform-ui](platform-ui/) | `install_platform_ui` | on |
| 4 | Automation assets | [asset-repository](asset-repository/) | `install_asset_repository` | off |
| 5 | MQ | [mq](mq/) | `install_mq` | on |
| 6 | ACE Dashboard | [ace-dashboard](ace-dashboard/) | `install_ace_dashboard` | on |
| 7 | ACE Designer | [ace-designer](ace-designer/) | `install_ace_designer` | on |
| 8 | ACE IntegrationRuntime | [ace-runtime](ace-runtime/) | `install_ace_runtime` | off |
| 9 | End-to-end monitoring | [e2e-monitoring](e2e-monitoring/) | `install_e2e_monitoring` | on |
| 10 | API Connect | [api-connect](api-connect/) | `install_api_connect` | off |
| 11 | Event Endpoint Management | [event-endpoint-mgmt](event-endpoint-mgmt/) | `install_event_endpoint_mgmt` | off |
| 12 | DataPower Gateway | [datapower](datapower/) | `install_datapower` | off |

## Quick start

```bash
cp terraform.tfvars.example terraform.tfvars      # choose modules and settings
export TF_VAR_entitlement_key="<your-entitlement-key>"
tofu init
tofu apply
tofu output urls
eval "$(tofu output -raw platform_ui_admin_credentials_command)"
tofu output -raw mq_admin_password
```

The defaults (cert-manager, Platform UI, MQ, ACE Dashboard and Designer, and end-to-end monitoring) take about 45–75 minutes on a fresh cluster. Platform UI (Keycloak) is the longest step.

## Install modes

App Connect and MQ can be installed in two ways:

| | Run from | Operators | Namespace | Sign-in | License |
|---|---|---|---|---|---|
| **Standalone** | the subsystem's own folder (`ace-dashboard/`, `ace-designer/`, `ace-runtime/`, `mq/`) | in its namespace, with its own OperatorGroup | any | its own (Keycloak off; MQ console `admin` user) | `AppConnectEnterprise*`; MQ license |
| **Platform**, `operator_scope = "cluster"` | this root module | `openshift-operators` (all namespaces) | any (default `ace`, `ibm-mq`) | Platform UI Keycloak | `CloudPakForIntegration*` |
| **Platform**, `operator_scope = "namespace"` (default) | this root module | the Platform UI namespace | must be the Platform UI namespace (`integration`) | Platform UI Keycloak | `CloudPakForIntegration*` |

Platform UI and its Keycloak are in `integration` either way. With cluster scope, the Keycloak operator goes in `ibm-common-services`, which the root creates.

Namespace scope can't put App Connect or MQ in their own namespaces. The IBM Integration and App Connect operators don't support OLM's `MultiNamespace` install mode (see their CSVs' `installModes`), so a namespace-scoped operator can't watch `integration`, `ace` and `ibm-mq` together. A namespace override for App Connect or MQ with `operator_scope = "namespace"` fails the plan.

**Changing `operator_scope` on an existing install** moves operators between namespaces, which would remove running ones. The root records the scope in its state and refuses a different one; Platform UI and end-to-end monitoring also refuse to plan if their operator Subscription is in the other scope. Run `tofu destroy`, then apply with the new scope.

## Settings

Each module has a settings map (`platform_ui`, `mq`, `ace_dashboard`, ...). It accepts any variable from that folder's `variables.tf`:

```hcl
platform_ui    = { replicas = 1 }
e2e_monitoring = { size = "medium", trace_clients = { my-app = {} } }
api_connect    = { install_fedapim = false, management = { profile = "n1xc4.m16" } }
```

- Keys you leave out use the module's default.
- An unknown key, such as a typo, fails the plan.
- The root sets a few values itself: `kubeconfig_path`, `entitlement_key`, `wait_for`, `require_cert_manager` and `mq_admin_password`.

The root also wires the modules together:

- **Shared Platform UI namespace.** Automation assets and end-to-end monitoring default to the Platform UI namespace, because they register with its Keycloak. Platform UI owns the namespace, the OperatorGroup and `ibm-entitlement-key`, and the other modules reuse them (`create_namespace`, `create_operator_group` and `create_pull_secret` are set to false).
- **Shared App Connect operator.** ACE Designer defaults to the Dashboard namespace and reuses its App Connect operator and pull secret (`operator_install = "never"`).
- **cert-manager check.** When this apply installs cert-manager, the modules' plan-time cert-manager check is off; the install order guarantees it instead. The same goes for the Platform UI check in Automation assets and end-to-end monitoring.
- **Tracing.** With `trace_installed_namespaces` (the default), end-to-end monitoring creates trace clients in the MQ and ACE namespaces: a ServiceAccount, the `e2em` token secret, a RoleBinding and the `e2em-ca` ConfigMap. To connect the queue managers and runtimes, see [e2e-monitoring/README.md](e2e-monitoring/README.md#sending-traces).
- **Platform mode for App Connect and MQ.** Dashboard and Designer get `license_use = "CloudPakForIntegrationNonProduction"` and `enable_integration_keycloak = true`; MQ gets `web_console_auth = "integration-keycloak"`. Override them per module in the settings maps. API Connect stays standalone (`cp4i = false`): its webhook allows `apiconnect-operator/cp4i = true` only for a management subsystem created by the top-level `APIConnectCluster` CR, and the annotation can't change after creation.
- **ACE runtime BAR upload.** With Keycloak on, the Dashboard API needs a token. The runtime module gets one at apply time from `/api/v1/tokens` as the Platform UI admin (`integration-admin-initial-temporary-credentials`, in the Platform UI namespace, or in `ibm-common-services` with cluster scope). If you changed that password, or want another user with the `dashboard-admin` role, set `ace_runtime = { dashboard_api_username = "...", dashboard_api_password = "..." }`.
- **MQ.** `cluster_ingress_domain` is read from the cluster, and the `admin` password is generated unless you set `mq_admin_password`.
- **API Connect.** The APIC operator watches only its own namespace, so it installs its own IBM Common Services operator there (`operators.install_common_services = true`, the default), even when foundational services run in `ibm-common-services`. Without it the ManagementCluster stays Blocked.

## MQ queue managers and flavors

The MQ operator is installed once. Then each entry in `mq.queue_managers` becomes a queue manager with its own *flavor*:

```hcl
mq = {
  queue_managers = {
    qm1    = {}                                   # flavor "default"
    qmldap = { flavor = "ldap", mqsc_vars = { ldap_password = "..." } }
    qmmtls = { flavor = "mtls" }                  # + client cert in Secret qmmtls-client-tls
    qmha   = { flavor = "nativeha" }
    qmpay  = { flavor = "./my-flavors/payments" } # your own folder
  }
}
```

Keep a separate tfvars file for each set of queue managers, and pick one with `tofu apply -var-file=mq-demo.tfvars`. See [mq-flavors.tfvars.example](mq-flavors.tfvars.example).

- **A flavor is a folder.** It holds `config.mqsc`, an optional `qm.ini` (otherwise `mq/flavors/default/qm.ini` is used) and an optional `flavor.json`. The built-in flavors are in [mq/flavors](mq/flavors): `default`, `ldap`, `mtls`, `nativeha`, `stream`, `iwhi` and `e2em`.
- **Base flavor.** A `flavor.json` with `"base": "default"` takes the base flavor's `config.mqsc` and `qm.ini` when its own folder has none, and merges the base's `vars` and `settings` under its own. `e2em` is built this way: it takes its qm.ini from `default`. A flavor name containing `/` is read as a path from the directory you run `tofu` in.
- **MQSC and qm.ini are templates.** They can use `${instance_name}`, `${qm_name}`, `${namespace}` and `${channel_name}` (default `<QMNAME>CHL`), plus the flavor's `flavor.json` `"vars"` and the entry's `mqsc_vars`.
- **Precedence.** A setting in the `queue_managers` entry wins over the flavor's `flavor.json` `"settings"`, and both win over the module-level `mq` settings. This applies to `availability_type`, `storage_*`, `mq_version`, `license`, `license_use`, `client_cert`, `sni_channels` and `e2e_monitoring`.
- **SNI Routes.** Each SVRCONN channel defined in the MQSC gets a passthrough Route. The Route's host contains only the channel name, so a channel name can be used by only one queue manager per cluster. The plan fails if two queue managers share one.
- **The tfvars file is the desired state.** Applying a file that leaves out a queue manager deletes that queue manager. One state holds one set of queue managers.

## ACE runtime tracing to end-to-end monitoring

```hcl
install_e2e_monitoring = true
ace_runtime = {
  enable_e2e_monitoring = true
}
```

Tracing can also be set per runtime (`runtimes = { orders = { enable_e2e_monitoring = true } }`). When any runtime traces:

- The runtime namespace becomes an e2e `trace_clients` entry: a ServiceAccount, the `e2em` token Secret and a RoleBinding.
- The IntegrationRuntimes are installed after end-to-end monitoring.
- Each tracing runtime gets its own vault, CA and serverconf Configurations that send OpenTelemetry traces to the collector.

## Several ACE runtimes

`ace_runtime.runtimes` works like `mq.queue_managers`: a map keyed by IntegrationRuntime name, each building its own BAR from its own Git source. Module-level `ace_runtime` settings are the defaults:

```hcl
ace_runtime = {
  enable_e2e_monitoring = true
  runtimes = {
    flightdetails = {}
    orders = {
      git_url         = "https://github.com/acme/ace-apps"
      git_context_dir = "orders"
      project_name    = "Orders"
      replicas        = 2
    }
  }
}
```

`urls.ace_runtime` lists each runtime's `api` (HTTPS flow endpoint) and `mcp` (MCP Runtime endpoint) URLs. Details: [ace-runtime/README.md](ace-runtime/README.md#runtimes).

This needs the local ACE install (`ibmint`) that the BAR build already uses. The details are in [ace-runtime/README.md](ace-runtime/README.md#end-to-end-monitoring).

## MQ tracing to end-to-end monitoring

```hcl
install_e2e_monitoring = true
mq = {
  queue_managers = {
    qm1 = { flavor = "e2em" } # or e2e_monitoring = true on any flavor
  }
}
```

The `e2em` flavor is `default` with per-queue-manager channel names and `"settings": { "e2e_monitoring": true }`. It has the same queues, users, authorities and qm.ini (taken from its base, `default`). The channels are `<channel>` (mqclient, in place of `DEV.APP.SVRCONN`) and `<channel>_MCP` (mcpuser, in place of `MCP.SVRCONN`). `<channel>` defaults to `<QMNAME>CHL`, so `qma` gets `QMACHL` and `QMACHL_MCP`. For a queue manager with `e2e_monitoring`:

- The MQ namespace becomes an e2e `trace_clients` entry: a ServiceAccount, the `e2em` token Secret, a RoleBinding and the `e2em-ca` ConfigMap with the OpenShift service CA.
- The queue manager is created after end-to-end monitoring.
- Its QueueManager gets the settings from the docs *Configuring Queue manager tracing for end-to-end monitoring*. That means `SPAN_FORMAT=otel`, `MONITOR_LEVEL`, `IBMMQ_RFH2_HEADERS_TO_EXPOSE`, `OTLP_EXPORTER_GRPC_ENDPOINT` (the Monitoring CR's `grpcs` endpoint), `OTEL_RESOURCE_ATTRIBUTES`, `OTEL_EXPORTER_OTLP_HEADERS` and `OTLP_EXPORTER_SSL_CACERT_PATH`. It also gets the CA file mounted at `/var/run/secrets/e2em`, and `telemetry.tracing.instana.enabled` with an empty agent host.
- The token is passed with `secretKeyRef` from the `e2em` Secret, so it never goes into Terraform state. When the token changes, a pod annotation holding its hash restarts the queue manager.

Optional `mq` keys: `e2e_otel_endpoint` (null = read from the Monitoring status), `e2e_monitor_level` (`normal`), `e2e_dest_monitor_level_off` (`["SYSTEM.REST.REPLY.QUEUE"]`), `e2e_token_secret` (`e2em`) and `e2e_ca_configmap` (`e2em-ca`).

Because the channel names follow the queue manager name, any number of `e2em` queue managers can run side by side, each with its own Routes: `qma = { flavor = "e2em" }`, `qmb = { flavor = "e2em" }`. A channel name is at most 20 characters, including `_MCP`. For a long queue manager name, set `channel_name`, for example `channel_name = "PAYCHL"`.

## Caveats

- **ACE runtime builds a BAR on your machine.** It needs git, curl and a local ACE install (`ace_runtime.ace_install_dir`), and it reads the Dashboard at apply time, after the Dashboard is Ready, so one apply installs Dashboard, Designer and runtime together.
- **One API Connect operator per cluster.** If another APIC operator already runs on the cluster (for example an `idig` install), it is reused, and its version and RBAC decide what you can deploy.
- **Order is decided at plan time.** Each module checks the cluster at plan time (is the operator already there? does the namespace exist?). Anything created by hand between `plan` and `apply` isn't taken into account.

## How it works

`modules/<folder>/` contains links to `../../<folder>/main.tf`, `variables.tf` and `outputs.tf`, but not to `providers.tf`. A module with its own `provider` blocks can't be used with `count`, so the root configures the providers once and every folder keeps a single copy of its code.

Each folder can still be applied on its own (`cd platform-ui && tofu apply`). That run uses the folder's own `providers.tf` and its own state.

Ordering works like this:

- Each module has an optional `wait_for` input. Every resource in the module depends on it.
- Each module has a `ready` output, which becomes known only after its last readiness wait.
- `modules.tf` passes the `ready` outputs of the modules a module needs into its `wait_for`.

`depends_on` on the module calls isn't used on purpose. It would push the modules' plan-time checks to apply time, and the plan would then fail on `count` values it can't know.

**Don't manage the same install from both places.** Use either this root module or the individual folders for a given cluster. A folder's `terraform.tfstate` isn't shared with the root state.

### Adding a variable to a module

`modules.tf` is generated from the modules' `variables.tf`. After adding or removing a variable, regenerate it:

```bash
perl gen-modules.pl . > modules.tf && tofu fmt modules.tf
```

Root-controlled values (namespaces, ordering, sharing) are defined at the top of `gen-modules.pl`.

## Uninstall

```bash
tofu destroy
```

Destroy removes the modules in reverse order: end-to-end monitoring and ACE first, cert-manager last. Each module deletes only what it created.

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
