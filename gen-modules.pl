#!/usr/bin/perl
# Generates modules.tf for the 16.2.1 root module from each submodule's variables.tf.
# usage: gen-modules.pl <root_dir> > modules.tf
use strict; use warnings;
my $root = shift;

# [ tf name, folder, toggle, comment, { var => expression } ]
my @mods = (
  [ 'cert_manager', 'cert-manager', 'install_cert_manager', '1. Red Hat cert-manager (needed by Platform UI, e2e monitoring, API Connect, ...)', {
      wait_for => 'null',
  } ],
  [ 'foundational_services', 'cp-foundational-services', 'install_foundational_services', '2. IBM Cloud Pak foundational services (optional; API Connect installs its own copy in its namespace)', {
      require_cert_manager => 'local.require_cert_manager',
      wait_for             => 'module.cert_manager[*].ready',
  } ],
  [ 'platform_ui', 'platform-ui', 'install_platform_ui', '3. Platform UI (and its Keycloak)', {
      entitlement_key      => 'var.entitlement_key',
      require_cert_manager => 'local.require_cert_manager',
      namespace            => 'local.pui_ns',
      operator_namespace   => 'try(var.platform_ui.operator_namespace, local.operator_namespace)',
      wait_for             => '[module.cert_manager[*].ready, kubernetes_namespace_v1.ibm_common_services[*].id]',
  } ],
  [ 'asset_repository', 'asset-repository', 'install_asset_repository', '4. Automation assets (in the Platform UI namespace)', {
      namespace             => 'local.ar_ns',
      operator_namespace    => 'try(var.asset_repository.operator_namespace, local.operator_namespace)',
      entitlement_key       => 'local.ar_shares_pui || var.entitlement_key == "" ? null : var.entitlement_key',
      create_namespace      => 'local.ar_shares_pui ? false : try(var.asset_repository.create_namespace, null)',
      create_operator_group => 'local.ar_shares_pui ? false : try(var.asset_repository.create_operator_group, null)',
      require_platform_ui   => 'var.install_platform_ui ? false : try(var.asset_repository.require_platform_ui, null)',
      wait_for              => 'module.platform_ui[*].ready',
  } ],
  [ 'mq', 'mq', 'install_mq', '5. IBM MQ queue manager (after Platform UI, for its Keycloak)', {
      entitlement_key        => 'var.entitlement_key',
      mq_admin_password      => 'local.mq_admin_password',
      cluster_ingress_domain => 'local.mq_ingress_domain',
      namespace              => 'local.mq_ns',
      operator_namespace     => 'try(var.mq.operator_namespace, local.operator_namespace)',
      create_namespace       => 'local.mq_shares_pui ? false : try(var.mq.create_namespace, null)',
      create_operator_group  => 'local.mq_shares_pui ? false : try(var.mq.create_operator_group, null)',
      create_pull_secret     => 'local.mq_shares_pui ? false : try(var.mq.create_pull_secret, null)',
      web_console_auth       => 'local.mq_web_console_auth',
      license                => 'try(var.mq.license, "L-VCNK-GTT2F3")',
      e2e_monitoring_namespace => 'coalesce(try(var.mq.e2e_monitoring_namespace, null), local.e2em_ns)',
      e2e_monitoring_instance  => 'coalesce(try(var.mq.e2e_monitoring_instance, null), try(var.e2e_monitoring.instance_name, null), "e2e-monitoring")',
      wait_for               => '[module.cert_manager[*].ready, module.platform_ui[*].ready]',
      e2e_wait_for           => '[for r in module.e2e_monitoring[*].ready : r if local.mq_e2e]',
  } ],
  [ 'ace_dashboard', 'ace-dashboard', 'install_ace_dashboard', "6. App Connect operator + Dashboard (after Platform UI, so the CP4I Keycloak is there if enabled)", {
      entitlement_key => 'var.entitlement_key',
      namespace       => 'local.ace_ns',
      operator_namespace => 'try(var.ace_dashboard.operator_namespace, local.operator_namespace)',
      license_use     => 'local.ace_license_use',
      enable_integration_keycloak => 'local.ace_keycloak',
      create_namespace            => 'local.ace_shares_pui ? false : try(var.ace_dashboard.create_namespace, null)',
      create_operator_group       => 'local.ace_shares_pui ? false : try(var.ace_dashboard.create_operator_group, null)',
      create_pull_secret          => 'local.ace_shares_pui ? false : try(var.ace_dashboard.create_pull_secret, null)',
      wait_for        => '[module.cert_manager[*].ready, module.platform_ui[*].ready]',
  } ],
  [ 'ace_designer', 'ace-designer', 'install_ace_designer', '7. App Connect Designer (reuses the Dashboard operator in the same namespace)', {
      entitlement_key    => 'var.entitlement_key',
      namespace          => 'local.designer_ns',
      operator_namespace => 'try(var.ace_designer.operator_namespace, local.operator_namespace)',
      license_use        => 'local.designer_license_use',
      enable_integration_keycloak => 'local.designer_keycloak',
      operator_install   => 'local.designer_shares_operator ? "never" : try(var.ace_designer.operator_install, null)',
      create_pull_secret => 'local.designer_shares_secret ? false : try(var.ace_designer.create_pull_secret, null)',
      wait_for           => '[module.cert_manager[*].ready, module.platform_ui[*].ready, module.ace_dashboard[*].ready]',
  } ],
  [ 'ace_runtime', 'ace-runtime', 'install_ace_runtime', '8. App Connect IntegrationRuntime (builds a BAR and deploys it through the Dashboard)', {
      namespace      => 'coalesce(try(var.ace_runtime.namespace, null), local.ace_ns)',
      dashboard_name => 'coalesce(try(var.ace_runtime.dashboard_name, null), try(var.ace_dashboard.instance_name, null), "ace-dashboard")',
      dashboard_api_credentials_secret => 'try(var.ace_runtime.dashboard_api_credentials_secret, null) != null || try(var.ace_runtime.dashboard_api_username, null) != null || !(local.ace_keycloak && var.install_platform_ui) ? try(var.ace_runtime.dashboard_api_credentials_secret, null) : { namespace = local.keycloak_ns, name = "integration-admin-initial-temporary-credentials" }',
      e2e_monitoring_namespace => 'coalesce(try(var.ace_runtime.e2e_monitoring_namespace, null), local.e2em_ns)',
      e2e_monitoring_instance  => 'coalesce(try(var.ace_runtime.e2e_monitoring_instance, null), try(var.e2e_monitoring.instance_name, null), "e2e-monitoring")',
      wait_for       => 'concat([module.ace_dashboard[*].ready, module.ace_designer[*].ready], [for r in module.e2e_monitoring[*].ready : r if local.ace_runtime_e2e])',
  } ],
  [ 'e2e_monitoring', 'e2e-monitoring', 'install_e2e_monitoring', '9. End-to-end monitoring (in the Platform UI namespace), after the MQ namespace and ACE so the traced namespaces exist. Queue managers with e2e_monitoring and an IntegrationRuntime with enable_e2e_monitoring wait for it', {
      entitlement_key       => 'var.entitlement_key',
      namespace             => 'local.e2em_ns',
      operator_namespace    => 'try(var.e2e_monitoring.operator_namespace, local.operator_namespace)',
      require_cert_manager  => 'local.require_cert_manager',
      require_platform_ui   => 'var.install_platform_ui ? false : try(var.e2e_monitoring.require_platform_ui, null)',
      create_namespace      => 'local.e2em_shares_pui ? false : try(var.e2e_monitoring.create_namespace, null)',
      create_operator_group => 'local.e2em_shares_pui ? false : try(var.e2e_monitoring.create_operator_group, null)',
      create_pull_secret    => 'local.e2em_shares_pui ? false : try(var.e2e_monitoring.create_pull_secret, null)',
      trace_clients         => 'local.trace_clients',
      wait_for              => '[module.platform_ui[*].ready, try(module.mq[0].namespace_ready, null), module.ace_dashboard[*].ready, module.ace_designer[*].ready]',
  } ],
  [ 'api_connect', 'api-connect', 'install_api_connect', '10. API Connect (off by default)', {
      entitlement_key => 'var.entitlement_key',
      cp4i            => 'local.apic_cp4i',
      operators       => 'merge(try(var.api_connect.operators, {}), { require_cert_manager = local.require_cert_manager })',
      wait_for        => '[module.cert_manager[*].ready, module.foundational_services[*].ready]',
  } ],
  [ 'event_endpoint_mgmt', 'event-endpoint-mgmt', 'install_event_endpoint_mgmt', '11. Event Endpoint Management: manager + Event Gateway (after Platform UI, for its Keycloak)', {
      entitlement_key       => 'var.entitlement_key',
      require_cert_manager  => 'local.require_cert_manager',
      namespace             => 'local.eem_ns',
      operator_namespace    => 'try(var.event_endpoint_mgmt.operator_namespace, local.operator_namespace)',
      create_namespace      => 'local.eem_shares_pui ? false : try(var.event_endpoint_mgmt.create_namespace, null)',
      create_operator_group => 'local.eem_shares_pui ? false : try(var.event_endpoint_mgmt.create_operator_group, null)',
      create_pull_secret    => 'local.eem_shares_pui ? false : try(var.event_endpoint_mgmt.create_pull_secret, null)',
      auth_type             => 'local.eem_auth_type',
      apic_integration      => 'merge({ apic_namespace = try(var.api_connect.namespace, null), admin_password = try(var.api_connect.post_install.admin_password, null) }, try(var.event_endpoint_mgmt.apic_integration, {}))',
      apic_wait_for         => 'module.api_connect[*].ready',
      wait_for              => '[module.cert_manager[*].ready, module.platform_ui[*].ready]',
  } ],
  [ 'datapower', 'datapower', 'install_datapower', '12. DataPower Gateway (reuses a DataPower operator that already watches its namespace, e.g. API Connect\'s)', {
      entitlement_key       => 'local.dp_shares_apic || local.dp_shares_pui || var.entitlement_key == "" ? null : var.entitlement_key',
      namespace             => 'local.dp_ns',
      operator_namespace    => 'local.dp_operator_namespace',
      operator_install      => 'local.dp_shares_apic ? "never" : try(var.datapower.operator_install, null)',
      create_namespace      => 'local.dp_shares_pui ? false : try(var.datapower.create_namespace, null)',
      create_operator_group => 'local.dp_shares_pui ? false : try(var.datapower.create_operator_group, null)',
      create_pull_secret    => 'local.dp_shares_apic || local.dp_shares_pui ? false : try(var.datapower.create_pull_secret, null)',
      wait_for              => '[module.platform_ui[*].ready, module.api_connect[*].operators_ready]',
  } ],
);

sub vars_of {
  my $f = shift; open my $fh, '<', $f or die "$f: $!"; local $/; my $s = <$fh>;
  return ($s =~ /^variable "([^"]+)"/mg);
}

print <<'EOT';
##############################################################################
# GENERATED by gen-modules.pl from each module's variables.tf; regenerate
# after adding a variable to a module (see README.md, "Adding a variable").
#
# One call per module, in dependency order. Each argument is either set by
# this root module (ordering, shared namespaces, pull secrets) or passed
# through from the module's settings map (var.<module>). A key that isn't in
# the map is passed as null, so the module's own default applies.
##############################################################################
EOT

my %known;
for my $m (@mods) {
  my ($name, $dir, $toggle, $comment, $ov) = @$m;
  my @vars = vars_of("$root/$dir/variables.tf");
  my %root_only = map { $_ => 1 } qw(kubeconfig_path wait_for entitlement_key mq_admin_password require_cert_manager apic_wait_for e2e_wait_for);
  $known{$name} = [ grep { !$root_only{$_} } @vars ];
  my $w = 0; for (@vars) { $w = length if length > $w }
  print "\n# $comment\nmodule \"$name\" {\n  count  = var.$toggle ? 1 : 0\n  source = \"./modules/$dir\"\n\n";
  for my $v (@vars) {
    my $e = $v eq 'kubeconfig_path' ? 'var.kubeconfig_path'
          : exists $ov->{$v}        ? $ov->{$v}
          :                           "try(var.$name.$v, null)";
    printf "  %-*s = %s\n", $w, $v, $e;
  }
  for my $k (keys %$ov) { die "$name: override for unknown variable $k\n" unless grep { $_ eq $k } @vars }
  print "}\n";
}

# Settings keys each module accepts (used to reject typos in the maps).
print "\nlocals {\n  module_settings_keys = {\n";
for my $m (@mods) {
  my $n = $m->[0];
  my @ok = @{$known{$n}};
  print "    $n = [", join(', ', map { "\"$_\"" } @ok), "]\n";
}
print "  }\n}\n";
