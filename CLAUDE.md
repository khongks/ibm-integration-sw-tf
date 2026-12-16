# CLAUDE.md

OpenTofu (or Terraform >= 1.5) code that installs IBM Integration Software 16.2.1 on OpenShift. Each top-level folder is a module that can be applied on its own. The root module composes them in one state. Releases are git tags (`v16.2.1`), not version folders.

## Layout

- `main.tf`, `variables.tf` and `outputs.tf` at the root: install flags (`install_<module>`), shared locals and ordering logic.
- `modules.tf` is **generated**: run `perl gen-modules.pl . > modules.tf && tofu fmt modules.tf` after changing any module's `variables.tf`. Root-only overrides (namespaces, `wait_for`, e2e wiring) live in `gen-modules.pl`. Variables in its `%root_only` list are never user-settable.
- `modules/<x>/` holds **symlinks** to `../../<x>/{main,variables,outputs}.tf` (and `mq/flavors`). Edit `<x>/`, never `modules/<x>/`. Each `<x>/providers.tf` is only used when the folder is applied on its own.
- Install order (`wait_for` chains): 1 cert-manager → 2 foundational services → 3 Platform UI → 4 asset repository → 5 MQ → 6 ACE Dashboard → 7 ACE Designer → 8 ACE runtime → 9 e2e monitoring → 10 API Connect → 11 Event Endpoint Management → 12 DataPower. Exception: MQ queue managers and ACE runtimes that trace wait **for** e2e monitoring, while e2e waits only for the MQ namespace.
- `lic-service*/` are standalone folders, not wired into the root.

## Running

```bash
export TF_VAR_entitlement_key="$(kubectl get secret ibm-entitlement-key -n ibm-mq \
  -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | python3 -c 'import json,sys,base64; a=list(json.load(sys.stdin)["auths"].values())[0]; print(a.get("password") or base64.b64decode(a["auth"]).decode().split(":",1)[1])')"
tofu plan -out=/tmp/x.tfplan && tofu apply /tmp/x.tfplan && rm -f /tmp/x.tfplan
```

- Never print the entitlement key or write it to a file. Saved plans embed it, so delete them after apply (`*.tfplan` is gitignored).
- `terraform.tfvars`, `mq-*.tfvars` and `*.tfstate` are gitignored and hold credentials. Ask before editing the user's `terraform.tfvars`.
- `mq-demo.tfvars` holds the demo queue managers. **The tfvars you apply is the desired state:** applying without `-var-file=mq-demo.tfvars` deletes the queue managers it alone defines.
- Ask before applying changes that restart workloads or touch shared cluster objects.

## Conventions

- Collections are maps keyed by name, with module-level variables as defaults: `mq.queue_managers` and `ace_runtime.runtimes`. There is no separate `instance_name`/`app_name`.
- Root `var.<module>` is `any`, and its keys are checked against `local.module_settings_keys` (generated). A stale key fails the plan.
- Module variables that the root may pass as `null` need `nullable = false` (otherwise `null` overrides the default).
- When you restructure resources, add `moved` blocks so existing cluster objects aren't recreated (see `mq/main.tf` and `ace-runtime/main.tf`).
- Secrets for workloads go through `secretKeyRef` or are built by local-exec scripts at apply time. Only hashes are kept in triggers or annotations, never values.
- Readiness waits are `null_resource` local-exec loops triggered by `sha256(yaml_body)`. MQ waits for `observedGeneration`.

### MQ flavors (`mq/flavors/<name>/`)

`config.mqsc` and `qm.ini` are templates (`${instance_name}`, `${qm_name}`, `${namespace}`, `${channel_name}` and flavor `vars`). `flavor.json` holds `{ "base", "vars", "settings" }`: `base` supplies missing files and merged vars/settings. Precedence: the `queue_managers` entry, then flavor settings, then base settings, then the module variable. SVRCONN channel names must be unique per cluster (SNI Route hosts). `default` has fixed names, so only one such queue manager per cluster. `e2em` = `default` with per-queue-manager channels plus OTel tracing.

### End-to-end monitoring tracing

- MQ (`e2e_monitoring` setting, flavor `e2em`): env vars from the IBM doc "Configuring Queue manager tracing for end-to-end monitoring". The token comes in via `secretKeyRef` on Secret `e2em`, and the CA from ConfigMap `e2em-ca`.
- ACE (`enable_e2e_monitoring`, per runtime): four `<name>-e2em-*` Configurations (vault, vaultkey, CA, serverconf) built with local `ibmint`. An input hash on `<name>-e2em-serverconf` makes reruns no-ops.
- The root adds the traced namespaces to e2e `trace_clients` automatically.

## Pitfalls already hit

- A `module.x[*].out` splat depends on the **whole** module in OpenTofu and caused a cycle. Use `try(module.x[0].out, null)`.
- A static reference to another module creates a graph edge even when filtered by a conditional.
- Data sources that depend on resources with pending changes are deferred to apply. Anything in `triggers` derived from them then becomes unknown and forces replacement, so keep triggers to what really defines the resource.
- Operators add fields to lists that are replaced as a whole. The App Connect operator adds `<app>-mcp-ba-creds` and `<app>-ir-adminssl` to `IntegrationRuntime.spec.configurations`, so read the live list and keep them. The MQ operator drops empty strings (`agentHost: ""`), which causes perpetual diffs.
- The App Connect webhook refuses to delete a Configuration still used by a runtime (destroy provisioners must tolerate that).
- The e2e monitoring license must match `monitoring_version` (12.4.17 → `L-ZQRR-PJL9T4`; 12.4.13 → `L-VCNK-GTT2F3`).
- `QueueManager.spec.queueManager.files[].configMap.items` are objects (`{ item: ... }`), not strings.
- Validate CR shapes with `kubectl apply --dry-run=server` before applying.

## Open items

- Confirm traces from MQ (`qma`, `qmb`) and ACE (`flightdetails`) actually appear in the e2e monitoring UI. In particular, check that `OTEL_EXPORTER_OTLP_HEADERS` expands `$(E2EM_TOKEN)` in the queue manager pod.
- Plan and apply a second ACE runtime (untested on the cluster).
- Leftover `Error` pods (exit 137) in namespace `ace` from earlier restarts can be deleted.
- `qmiwhi` (flavor `iwhi`): image / tracing-exit start-up issue not yet resolved.
- Other modules' waits could also check `observedGeneration`, as MQ's does.
