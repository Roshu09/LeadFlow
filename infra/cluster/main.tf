# Stage 1 of 2: the cluster itself.
#
# Why two stages: the Kubernetes provider needs a reachable cluster as soon as it
# is configured, so the cluster has to exist before anything inside it is planned.
# The cluster and the things running in it also change at different speeds.

terraform {
  required_version = ">= 1.6"
}

locals {
  cluster_name = "leadflow"
  config_file  = "${path.module}/k3d.yaml"
}

# Terraform has no built-in resource for k3d, so this runs the k3d CLI. The
# cluster is defined in k3d.yaml, and the check-then-create makes re-running
# "apply" safe. Quotes matter: the project path may contain spaces.
resource "terraform_data" "cluster" {
  input = local.cluster_name

  # Editing k3d.yaml replaces the cluster, so the file and the cluster cannot drift.
  triggers_replace = filesha256(local.config_file)

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = "k3d cluster get '${local.cluster_name}' >/dev/null 2>&1 || k3d cluster create --config '${local.config_file}'"
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/bin/bash", "-c"]
    command     = "k3d cluster delete '${self.input}'"
  }
}

output "kube_context" {
  description = "kubectl context of the new cluster."
  value       = "k3d-${local.cluster_name}"
  depends_on  = [terraform_data.cluster]
}
