# Stage 2 of 2: what runs inside the cluster and does not change per release:
# the namespace, the database and its credentials. The apps themselves are
# deployed by the pipeline with Helm, so a release never needs Terraform.

terraform {
  required_version = ">= 1.6"

  required_providers {
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 3.0" }
    random     = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}

resource "kubernetes_namespace_v1" "leadflow" {
  metadata {
    name = var.namespace
  }
}

# The database password is generated, never typed or committed. Letters and
# digits only, so it can go into a connection URL without escaping.
resource "random_password" "db" {
  length  = 24
  special = false
}

# This Secret is how the password travels from here to the pods: the database
# reads POSTGRES_PASSWORD, and the API reads DATABASE_URL. Both come from the
# Secret by reference, so the value never appears in a manifest or a log.
resource "kubernetes_secret_v1" "db" {
  metadata {
    name      = "leadflow-db"
    namespace = kubernetes_namespace_v1.leadflow.metadata[0].name
  }

  data = {
    POSTGRES_PASSWORD = random_password.db.result
    DATABASE_URL      = "postgres://leadflow:${random_password.db.result}@leadflow-db:5432/leadflow"
  }
}
