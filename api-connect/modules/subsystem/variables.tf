variable "kubeconfig_path" {
  type = string
}

variable "namespace" {
  type = string
}

variable "api_version" {
  description = "e.g. management.apiconnect.ibm.com/v1beta1"
  type        = string
}

variable "kind" {
  description = "e.g. ManagementCluster"
  type        = string
}

variable "plural" {
  description = "Resource plural used by the wait script, e.g. managementclusters"
  type        = string
}

variable "name" {
  type = string
}

variable "annotations" {
  type    = map(string)
  default = {}
}

variable "spec" {
  type = any
}

variable "wait_retries" {
  description = "Number of 30-second polls for condition Ready=True."
  type        = number
  default     = 60
}
