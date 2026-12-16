# ace-runtime

OpenTofu/Terraform module that deploys an **App Connect Enterprise application from a Git repository**. The default app is [khongks/FlightDetails](https://github.com/khongks/FlightDetails), a REST API. The module takes it through three steps:

1. **Build the BAR file locally.** It runs `git clone`, then a headless Toolkit build (`mqsicreatebar -cleanBuild`) from your local ACE install. The Toolkit build runs the project builders, so it generates `gen/` sources, such as the REST API main flow `gen/<Project>.msgflow`. `ibmint package` doesn't generate these (see [Choosing the builder](#choosing-the-builder)).
2. **Upload the BAR file to the ACE Dashboard.** It runs `curl -X PUT <dashboard-api>/api/v1/bar-files/<name>`.
3. **Run it.** An `IntegrationRuntime` is created with `spec.barURL` set to the uploaded BAR's content-server URL.

```
 your machine                                 OpenShift
 ┌────────────────────────────┐   PUT        ┌──────────────────────┐
 │ git clone @ commit         │ ───────────▶ │ ACE Dashboard        │
 │ mqsicreatebar → x.bar      │  bar-files   │ content server :3443 │
 └────────────────────────────┘              └──────────┬───────────┘
                                                        │ barURL
                                              ┌─────────▼───────────┐
                                              │ IntegrationRuntime  │
                                              └─────────────────────┘
```

The BAR shows up in the Dashboard UI under **BAR files**, like one uploaded by hand.

## How versions work

- Terraform resolves the commit to build: the head of `git_ref` on GitHub, or `git_commit` if you set it.
- The BAR is named `<project_name>-<commit12>-<build-id>.bar`, for example `FlightDetails-1648b261d983-7393f9.bar`. The build id is a hash of the build settings (`bar_builder`, `git_context_dir`, `project_name`), so changing how the BAR is built also produces a new BAR.
- When a new commit lands on the branch, the next `tofu apply` builds and uploads a new BAR. It then rolls the IntegrationRuntime to the new `barURL`.
- Running apply again with no new commit changes nothing. If a BAR with that name is already in the Dashboard (for example after the state was lost), the build and upload are skipped.
- Old BARs are kept in the Dashboard. To roll back, set `git_commit` to an earlier commit and apply.

## Prerequisites

- **`../ace-dashboard` applied**, which provides:
  - the App Connect operator
  - a **Ready** Dashboard with `spec.api.enabled: true` (the default) and storage that isn't `none`
  - with Keycloak on (Platform UI clusters), a user with the `dashboard-admin` role: `dashboard_api_username` and `dashboard_api_password`, or `dashboard_api_credentials_secret`
- **On the machine that runs apply:**
  - a local **App Connect Enterprise** install **with the Toolkit** (`tools/mqsicreatebar`). On macOS the default `/Applications/IBM App Connect Enterprise` is used. Elsewhere, set `ace_install_dir` to the install directory. On a Linux machine without a display, `mqsicreatebar` needs a virtual X server (for example `xvfb-run`).
  - `git`, `curl`, `bash` and `kubectl`
  - `tofu` or `terraform` (>= 1.5)
- **Network access** from that machine to GitHub, `api.github.com`, the Dashboard API route and the cluster API.

Nothing needs to be on your PATH. The build calls `mqsicreatebar` and `ibmint` from `ace_install_dir`.

## Quick start

```bash
cd ace-runtime
cp terraform.tfvars.example terraform.tfvars   # adjust if needed
tofu init
tofu apply
```

Then test it:

```bash
tofu output bar_url
URL=$(tofu output -raw http_url)
curl -s "$URL/api/airline/flightdetails"        # base path /api/airline comes from the OpenAPI servers.url
```

The repo's `test/` scripts work too. Set `PROTOCOL=http`, `ISERVER_HOSTNAME=<route host>` and `ISERVER_PORT=80`.

To build the BAR by hand, without Terraform, run the same commands the module runs:

```bash
mkdir -p ws && git clone https://github.com/khongks/FlightDetails ws/FlightDetails
"/Applications/IBM App Connect Enterprise/tools/mqsicreatebar" \
  -data "$PWD/ws" -b "$PWD/FlightDetails.bar" -a FlightDetails -cleanBuild
```

### Choosing the builder

| `bar_builder` | What it does | When to use it |
|---|---|---|
| `mqsicreatebar` (default) | Headless Toolkit build. Runs the project builders (REST API, maps, ESQL, and so on), generates `gen/` sources and compiles them into the BAR. Takes about 1 minute. | REST API projects, or any repo that doesn't commit generated files. |
| `ibmint` | `ibmint package`: runtime-only packaging, about 1 second. **Generates nothing.** Its options (`--compile-maps-and-schemas`, `--include-all-artifacts`, …) don't create `gen/` flows. | Projects with no generated sources, or repos where `gen/` is committed. |

For example, a FlightDetails BAR built with `ibmint` has no `gen.FlightDetails.cmf`. At deploy time it fails with *BIP6307E: implementing message flow 'gen.FlightDetails' could not be found*. The module checks for this after the build and stops before uploading.

## Configuration

### Runtimes

`runtimes` lists the IntegrationRuntimes to deploy, keyed by runtime name. Each one builds its own BAR from its own Git source. The default is `{ flightdetails = {} }`.

```hcl
runtimes = {
  flightdetails = {}                          # every setting from the module-level variables
  orders = {
    git_url               = "https://github.com/acme/ace-apps"
    git_context_dir       = "orders"
    project_name          = "Orders"
    replicas              = 2
    memory_limit          = "2Gi"
    enable_e2e_monitoring = false
    configurations        = ["orders-db-policy"]  # your own Configurations
  }
}
```

Every module-level variable marked *per runtime* below is a default. An entry can override it with a field of the same name: `git_url`, `git_ref`, `git_commit`, `git_context_dir`, `project_name`, `bar_builder`, `ace_version`, `license`, `license_use`, `replicas`, `cpu_*`, `memory_*`, `enable_e2e_monitoring` and `e2e_span_processor`. `configurations` adds App Connect Configurations to that runtime's `spec.configurations`. Configurations the operator adds itself (such as `<name>-mcp-ba-creds`) are kept.

The BARs build in parallel, each in `.build/<bar-name>/`. Removing an entry deletes its IntegrationRuntime; its BAR stays in the Dashboard.

### Variables

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig for the providers and the wait script. |
| `namespace` | `ace` | Namespace of the App Connect operator, where the runtime is created. |
| `dashboard_name` | `ace-dashboard` | Dashboard the BAR is uploaded to. |
| `dashboard_namespace` | `null` | Namespace of the Dashboard. Defaults to `namespace`. |
| `dashboard_api_url` | `null` | Dashboard API URL. Defaults to the Dashboard's `status.adminApiUrl` (its route). |
| `dashboard_api_insecure` | `true` | Skip TLS verification on the API route (`curl -k`). |
| `dashboard_api_username` | `null` | Keycloak user with the `dashboard-admin` role, used when the Dashboard uses Keycloak. |
| `dashboard_api_password` | `null` | Its password (sensitive). |
| `dashboard_api_credentials_secret` | `null` | `{ namespace, name }` of a Secret with `username` and `password` keys, used when `dashboard_api_username` is null. The root module sets it to the Platform UI admin secret. |
| `runtimes` | `{ flightdetails = {} }` | IntegrationRuntimes to deploy. See [Runtimes](#runtimes). |
| `bar_builder` | `mqsicreatebar` | *Per runtime.* `mqsicreatebar` (Toolkit, generates `gen/`) or `ibmint` (runtime-only). |
| `ace_install_dir` | `/Applications/IBM App Connect Enterprise` | Local ACE install that contains `tools/mqsicreatebar` and `server/bin`. |
| `git_url` | FlightDetails repo | *Per runtime.* Git repo with the ACE project. |
| `git_ref` | `main` | *Per runtime.* Branch or tag. |
| `git_commit` | `null` | *Per runtime.* Pinned commit. When null, the head of `git_ref` is used (github.com only). |
| `git_context_dir` | `""` | *Per runtime.* Repo subdirectory that holds the project's `.project` file. |
| `project_name` | `FlightDetails` | *Per runtime.* Project name from `.project`, also used as the BAR name prefix. |
| `ace_version` | `13.0.9.0-r1` | *Per runtime.* Runtime version. |
| `license` | `L-RJGW-BUAA2R` | *Per runtime.* License ID. Use `L-FKNW-4ZEBCP` for 13.0.9.1-r1. |
| `license_use` | `AppConnectEnterpriseNonProduction` | *Per runtime.* License use. See `../ace-dashboard/README.md`. |
| `replicas` | `1` | *Per runtime.* Runtime replicas. |
| `cpu_request` / `cpu_limit` | `300m` / `1` | *Per runtime.* Runtime CPU. |
| `memory_request` / `memory_limit` | `512Mi` / `1Gi` | *Per runtime.* Runtime memory. |
| `runtime_wait_retries` | `45` | Number of 20 s polls for the runtime to become `Ready`. |

### Deploying another app

Add an entry to `runtimes`:

1. Its key is the IntegrationRuntime name.
2. Set `git_url` and `git_ref`.
3. Set `project_name` to the name in the project's `.project` file.
4. Set `git_context_dir` if the project isn't at the repo root.

The build packages a single project. For apps that use shared libraries or several projects, extend the build script in `null_resource.bar` (`main.tf`): copy each project into `$BUILD_DIR/ws` and add one `--project` flag per project.

If the app needs runtime configuration (policies, credentials, `server.conf.yaml`), create App Connect `Configuration` objects and list them in the entry's `configurations`. FlightDetails doesn't need any.

Build output goes to `.build/<bar-name>/` in this folder. It's in `.gitignore` and safe to delete.

## Outputs

| Output | Description |
|---|---|
| `runtimes` | Per runtime: `integration_runtime` (`namespace/name`), `git_url`, `git_commit`, `bar_name`, `bar_url` (its `spec.barURL`), `http_url` / `https_url` (flow endpoints), `mcp_url` (MCP Runtime endpoint), `endpoints` and `e2e_configurations`. |
| `urls` | Per runtime: `api` (HTTPS flow endpoint) and `mcp` (MCP Runtime endpoint). |
| `e2e_monitoring` | OTLP endpoint and the runtimes that trace (null when none does). |

## End-to-end monitoring

Set `enable_e2e_monitoring = true` to send OpenTelemetry traces to end-to-end monitoring. Set it module-wide, or per entry of `runtimes`. This follows IBM's doc "Configuring App Connect runtime tracing for end-to-end monitoring". At apply time, a local script does these steps:

1. Reads the trace-client token from Secret `e2em` in `namespace`. [../e2e-monitoring](../e2e-monitoring) creates it for each namespace listed in its `trace_clients`.
2. Builds an ACE vault with the local `ibmint`. The vault holds an `opentelemetry` credential named `e2em` (auth type `accessToken`), exported as an archive with a random key.
3. Creates four Configurations per runtime (`<app>` is the runtime name) and adds them to its IntegrationRuntime:

| Configuration | Type | Holds |
|---|---|---|
| `<app>-e2em-vault` | vaultarchive | the vault with the credential |
| `<app>-e2em-vaultkey` | vaultarchivekey | its archive key |
| `<app>-e2em-ca` | generic | `e2em-ca.crt`, the OpenShift service CA, extracted to `/home/aceuser/generic` |
| `<app>-e2em-serverconf` | serverconf | `OpenTelemetryManager`: gRPC endpoint, PEM truststore, `openTelemetryGrpcSecurityId: e2em` |

The endpoint defaults to the Monitoring CR's internal `grpcs` endpoint, for example `https://e2e-monitoring-e2em-collector.integration.svc:11801`. Set `e2e_otel_endpoint` to override it.

The token and keys never enter Terraform state or plan output: only sha256 hashes of the token and CA do. So a new token, CA or endpoint rebuilds the Configurations and restarts the runtimes that trace. The script stores a hash of its inputs on `<app>-e2em-serverconf`. When nothing has changed (for example, when an upstream change only made the plan re-read them), it does nothing: no rebuild and no restart.

From the root module, add `ace_runtime = { enable_e2e_monitoring = true }`, or set it on one entry of `ace_runtime.runtimes`. The root then adds the runtime namespace to the e2e `trace_clients` and installs the runtime after e2e monitoring.

## Troubleshooting

**"No ACE Toolkit (tools/mqsicreatebar) found under …"**: set `ace_install_dir` to your ACE install. If you only have the runtime, use `bar_builder = "ibmint"` and commit `gen/` to the repo.

**BIP6307E "implementing message flow 'gen.<Project>' could not be found"** (or the build stops with "restapi.descriptor references 'gen/….msgflow'"): the BAR was built without the REST API's generated main flow. Use `bar_builder = "mqsicreatebar"` (the default), which generates `gen/` during the build. The BAR name changes with the builder, so the next apply builds a new BAR and moves the runtime to it.

**`mqsicreatebar` / `ibmint package` fails**: the error is printed in the apply output. Either the project doesn't compile, or `project_name` / `git_context_dir` don't match the repo. Try the manual build commands above.

**Upload fails with HTTP 401/403**: the token user lacks the `dashboard-admin` role, or its password changed; set `dashboard_api_username` / `dashboard_api_password`. HTTP 5xx: check the Dashboard pod and its storage.

**"BAR … was not found in the Dashboard after upload"**: list what's in the Dashboard with `curl -sk <dashboard-api-url>/api/v1/bar-files`.

**GitHub lookup returns HTTP 403**: you've hit the unauthenticated rate limit (60 requests per hour). Set `git_commit`.

**Runtime not Ready**:
`kubectl describe integrationruntimes.appconnect.ibm.com flightdetails -n ace`, then `kubectl logs -n ace -l app.kubernetes.io/name=flightdetails`.

**Rebuild the same commit**: delete the BAR in the Dashboard UI (or with `DELETE /api/v1/bar-files/<name>`), then run `tofu apply -replace=null_resource.bar`.

## Limitations

- **Dashboard authentication**: when the Dashboard uses Keycloak, `scripts/dashboard-token.sh` gets a token at apply time with `POST /api/v1/tokens` (Basic auth, a `dashboard-admin` user) and sends `Authorization: Bearer <token>` on the upload and the BAR lookup. The Platform UI admin's initial password is temporary; once you change it, set `dashboard_api_username` / `dashboard_api_password`.
- **BARs aren't deleted** from the Dashboard on destroy or upgrade. That keeps rollback possible, but you need to clean up old versions in the Dashboard UI.
- **Local ACE version**: the BAR is built with your local ACE version. For ESQL/REST projects like FlightDetails this runs fine on a newer 13.0.x runtime. For projects with maps, schemas or Java, keep your local ACE close to `ace_version`.

## Uninstall

```bash
tofu destroy
```

This removes the IntegrationRuntime and waits for it to go. Uploaded BARs stay in the Dashboard. The operator, the Dashboard and the namespace belong to `../ace-dashboard`.
