variable "kubeconfig_path" {
  description = "Kubeconfig file that holds the cluster context."
  type        = string
  default     = "~/.kube/config"
}

variable "kube_context" {
  description = "Context to use. k3d names it k3d-<cluster name>."
  type        = string
  default     = "k3d-leadflow"
}

variable "namespace" {
  description = "Namespace for LeadFlow."
  type        = string
  default     = "leadflow"
}
