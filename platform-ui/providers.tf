# Provider configuration for running this folder on its own.
# Kept out of main.tf so the root module (../main.tf) can call this module
# with count (it links main.tf, variables.tf and outputs.tf only).

provider "kubernetes" {
  config_path = local.kubeconfig
}

provider "kubectl" {
  config_path      = local.kubeconfig
  load_config_file = true
}
