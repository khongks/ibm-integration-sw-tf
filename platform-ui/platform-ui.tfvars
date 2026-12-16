##############################################################################
# platform-ui.tfvars: your settings (use with -var-file=platform-ui.tfvars,
# or rename to terraform.tfvars to load it automatically).
# See terraform.tfvars.example for all options.
##############################################################################

# Path to your OCP cluster kubeconfig
kubeconfig_path = "~/.kube/config"

# Namespace where CP4I Platform UI will be installed
namespace = "integration"

# CASE 9.0.2 = operator 9.0.2 = CP4I 16.2.1 (channel v9.0).
# Upgrades the 8.3.3 operator already installed in this namespace.
catalog_sources_url = "https://raw.githubusercontent.com/IBM/cloud-pak/master/repo/case/ibm-integration-platform-navigator/9.0.2/OLM/catalog-sources.yaml"
channel             = "v9.0"

# Name for the PlatformNavigator CR
instance_name = "platform-ui"

# CP4I version (must be supported by the operator: 9.0.x = 16.2.1)
integration_version = "16.2.1"

# Replicas: 3 for HA (production), 1 for non-HA / dev
replicas = 3

# 16.2.1 license: L-VCNK-GTT2F3 or L-DPTV-SYNAFJ (https://ibm.biz/integration-licenses)
license = "L-VCNK-GTT2F3"

# Maximum retries (x 30 s each) to wait for the operator CSV to become ready
csv_wait_retries = 40

# storage_class was removed: PlatformNavigator 16.2.x has no storage field.
