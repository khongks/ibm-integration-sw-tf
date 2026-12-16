# e2e-monitoring

OpenTofu/Terraform module that installs **IBM Integration Software end-to-end monitoring** (`Monitoring`, `integration.ibm.com/v1beta1`) on OpenShift. It installs the **end-to-end monitoring operator** (`ibm-integration-monitoring`) only if it isn't already there. It is part of the IBM Integration Software 16.2.1 stack.

End-to-end monitoring traces transactions across queue managers, App Connect integration runtimes, API Connect gateways and Event Gateways using OpenTelemetry. A Monitoring instance deploys three components:

- **UI**, where you view transactions and dashboards and manage the configuration.
- **OTel collector**, which receives OTLP/gRPC traces.
- **OpenSearch datastore**, which stores the traces.

It does the following, in order:

0. **Checks:**
   - cert-manager is running.
   - Platform UI is installed (the `IntegrationKeycloakClient` CRD exists).
   - `storage_class` exists.
   - Whether an `ibm-integration-monitoring.*` CSV already exists. If one exists and this module didn't install it, **steps 1–3 are skipped**.
1. Applies the CASE CatalogSource `ibm-integration-monitoring-catalog` and waits for it to be `READY`.
2. Creates the namespace, the `ibm-entitlement-key` pull secret and the OperatorGroup. Each one that already exists is reused.
3. Creates the Subscription `ibm-integration-monitoring` (channel `v1.0`) and waits for CSV `ibm-integration-monitoring.v1.0.3`.
4. Creates the `Monitoring` CR and waits for condition `Ready=True`.
5. Optional: sets up **trace clients**. See [Sending traces](#sending-traces).

Installation follows the IBM docs:

- [Installing the operators by using the CLI](https://www.ibm.com/docs/en/cloud-paks/cp-integration/16.2.1?topic=operators-installing-by-using-cli) (row *IBM Cloud Pak for Integration end-to-end monitoring*)
- [Deploying end-to-end monitoring by using the CLI](https://www.ibm.com/docs/en/SSMFUSA_16.2.1/install/deploy_e2e_monitoring.html)

## Versions

| CASE (`catalog_sources_url`) | `channel` | `monitoring_version` | `license` |
|---|---|---|---|
| `ibm-integration-monitoring/1.0.3` (default) | `v1.0` | `12.4.17` | `L-ZQRR-PJL9T4` (IBM Integration) or `L-JUCL-7PARRZ` (Reserved); also the older `L-VEMB-RABZSN` / `L-UHEB-WGGTYF` |
| `ibm-integration-monitoring/1.0.2` (16.2.1 docs) | `v1.0` | `12.4.13` | `L-VCNK-GTT2F3` or `L-DPTV-SYNAFJ` |

## Prerequisites

- [../cert-manager](../cert-manager/).
- [../platform-ui](../platform-ui/), installed in the **same namespace** (`integration` by default). The operator registers the monitoring UI as a Platform UI Keycloak client, and the instance appears on the Platform UI home page. Because the namespace is shared, this module also reuses Platform UI's OperatorGroup and `ibm-entitlement-key`. The operator supports OwnNamespace.
- A block StorageClass with ReadWriteOnce volumes (default `ocs-storagecluster-ceph-rbd`).
- An IBM Entitlement Key (`export TF_VAR_entitlement_key=...`). You only need it if `ibm-entitlement-key` doesn't exist in the namespace yet.
- `tofu` or `terraform` (>= 1.5), plus `kubectl` and `bash`.

## Quick start

```bash
cd e2e-monitoring
cp terraform.tfvars.example terraform.tfvars
tofu init
tofu apply
tofu output ui_url
```

## Sizing

`size` selects one of the operator's own example profiles:

| `size` | Collector | OpenSearch | Data / deployment volume | UI |
|---|---|---|---|---|
| `small` (default) | 1 × 500m / 3Gi | 1 × 500m / 2Gi | 2Gi / 2Gi | 1 |
| `medium` | 2 × 700m / 3Gi | 3 × 1 CPU / 3Gi | 16Gi / 4Gi | 1 |
| `large` | 3 × 800m / 4Gi | 3 × 2 CPU / 4Gi | 60Gi / 10Gi | 2 |

To override the volume sizes, set `data_storage_size` or `deployment_storage_size`. To set retention, use `data_retention_days` (default 7). Other spec fields go in `spec_overrides`, such as `configurations.mailConfig` for notifications.

## Sending traces

For each namespace whose instances should send traces, add an entry to `trace_clients`. The module then follows the docs topic *Creating a service account for authentication*:

```hcl
trace_clients = {
  mq  = {}   # ServiceAccount e2em, Secret e2em (token), RoleBinding, ConfigMap e2em-ca
  ace = {}
}
```

For each namespace this creates:

- a ServiceAccount, plus its long-lived token Secret **`e2em`**
- a RoleBinding in the monitoring namespace to the operator's Role `<instance_name>-e2em-traces`
- a ConfigMap `e2em-ca` with the OpenShift service CA injected (key `service-ca.crt`)

Then:

1. Get the collector URL in the monitoring UI, under **Manage > OTel EndPoint**.
2. Get the token: `tofu output trace_client_token_commands`.
3. Configure the instances.

   **Queue manager** (`QueueManager` spec):
   ```yaml
   spec:
     queueManager:
       env:
         - { name: SPAN_FORMAT, value: otel }
         - { name: MONITOR_LEVEL, value: normal }
         - { name: IBMMQ_RFH2_HEADERS_TO_EXPOSE, value: "tId,cmp,messaging.ibmmq.qmgr.host" }
         - { name: OTLP_EXPORTER_GRPC_ENDPOINT, value: "https://<collector-host>:<port>" }
         - { name: OTEL_RESOURCE_ATTRIBUTES, value: "tId=cloudpak,cmp=IBM MQ,messaging.ibmmq.qmgr.host=<qm-name>" }
         - { name: OTEL_EXPORTER_OTLP_HEADERS, value: "authorization=Bearer <token>" }
         - { name: OTLP_EXPORTER_SSL_CACERT_PATH, value: /var/run/secrets/e2em/service-ca.crt }
       files:
         - configMap:
             name: e2em-ca
             defaultMountPath: /var/run/secrets/e2em
             items: [{ item: service-ca.crt }]
     telemetry:
       tracing:
         instana: { enabled: true, agentHost: "" }
   ```

   **App Connect integration runtime:**
   1. Store the token as an `opentelemetry` credential in a vault archive (`ibmint set credential --credential-type opentelemetry --credential-name e2em --auth-type accessToken ...`).
   2. Add the CA certificate as a generic Configuration.
   3. Add a `server.conf.yaml` with `OpenTelemetryManager.openTelemetryEnabled: true`, `exporterOtlpGrpcEndpoint: <collector>`, `openTelemetryTruststoreType: PEM`, `openTelemetryTruststoreFile: /home/aceuser/generic/e2em-ca.crt` and `openTelemetryGrpcSecurityId: e2em`.

   For details, see *Configuring App Connect runtime tracing for end-to-end monitoring* in the docs.

This module doesn't configure the instances themselves, because the collector endpoint and token only exist after it has run. From the root module, MQ (flavor `e2em`, or `e2e_monitoring = true`) and the ACE runtime (`enable_e2e_monitoring = true`) are configured automatically. See the root README.

## Configuration

| Variable | Default | Description |
|---|---|---|
| `kubeconfig_path` | `~/.kube/config` | Kubeconfig used by the providers **and** the scripts. |
| `entitlement_key` | `""` | Only needed if `ibm-entitlement-key` doesn't exist yet. |
| `operator_install` | `auto` | `auto`, `always` or `never`. |
| `require_cert_manager` / `require_platform_ui` | `true` | Fail the plan if cert-manager or Platform UI is missing. |
| `catalog_sources_url` | CASE `1.0.3` | `catalog-sources-linux-amd64.yaml` URL. |
| `namespace` | `integration` | Same namespace as Platform UI. |
| `channel` | `v1.0` | Must match the CASE. |
| `instance_name` | `e2e-monitoring` | Monitoring CR name. |
| `monitoring_version` | `12.4.17` | `spec.version`. |
| `license` | `L-ZQRR-PJL9T4` | Must match `monitoring_version` (see [Versions](#versions)); the operator's webhook rejects a mismatch. |
| `size` | `small` | `small`, `medium` or `large`. |
| `storage_class` | `ocs-storagecluster-ceph-rbd` | Block, RWO. |
| `data_storage_size` / `deployment_storage_size` | profile | Volume sizes. |
| `data_retention_days` | `null` (7) | OpenSearch retention. |
| `rule_violation_schedule` | `null` | Cron schedule for the rule-violation job. |
| `ui_route_host` | `null` | Custom UI hostname. |
| `spec_overrides` | `{}` | Extra top-level spec fields. |
| `trace_clients` | `{}` | See [Sending traces](#sending-traces). |
| `catalog_wait_retries` / `csv_wait_retries` / `monitoring_wait_retries` | `20` / `40` / `60` | Number of polls (15 s for the catalog, 30 s for the rest). |

Everything this module creates is labelled `ibm-integration-tf/owner=e2e-monitoring`.

## Outputs

| Output | Description |
|---|---|
| `ui_url`, `endpoints` | Monitoring UI URL and all status endpoints. |
| `operator_installed`, `existing_operator_csvs`, `catalog_source_name` | Whether the operator was installed or reused. |
| `traces_role` | Role that trace clients are bound to. |
| `trace_client_token_commands` | Per namespace: the command that prints the token. |
| `trace_client_ca_configmaps` | Per namespace: the CA ConfigMap name. |

## Uninstall

```bash
tofu destroy
```

Destroy deletes the trace-client objects and then the Monitoring CR. It waits for the operator to clean up the CR before going on. If this module installed the operator, the Subscription, the CSV and the CatalogSource are removed as well. The namespace, OperatorGroup and pull secret are only deleted if this module created them, so a namespace shared with Platform UI is kept. CRDs are kept. If OpenSearch PVCs are left behind, delete them by hand.
