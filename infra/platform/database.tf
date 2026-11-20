# PostgreSQL as a single-replica StatefulSet using the official image.
# Chosen over a third-party Helm chart: fewer moving parts, and every line is
# readable. For a real production setup I would use a managed database instead
# (see NOTES.md, cost section).

locals {
  db_labels = {
    "app.kubernetes.io/name"    = "leadflow-db"
    "app.kubernetes.io/part-of" = "leadflow"
  }
}

# Headless Service: gives the database the stable name "leadflow-db".
resource "kubernetes_service_v1" "db" {
  metadata {
    name      = "leadflow-db"
    namespace = kubernetes_namespace_v1.leadflow.metadata[0].name
    labels    = local.db_labels
  }

  spec {
    cluster_ip = "None"
    selector   = local.db_labels

    port {
      name        = "postgres"
      port        = 5432
      target_port = 5432
    }
  }
}

resource "kubernetes_stateful_set_v1" "db" {
  metadata {
    name      = "leadflow-db"
    namespace = kubernetes_namespace_v1.leadflow.metadata[0].name
    labels    = local.db_labels
  }

  spec {
    service_name = kubernetes_service_v1.db.metadata[0].name
    replicas     = 1

    selector {
      match_labels = local.db_labels
    }

    template {
      metadata {
        labels = local.db_labels
      }

      spec {
        container {
          name  = "postgres"
          image = "postgres:16"

          port {
            name           = "postgres"
            container_port = 5432
          }

          env {
            name  = "POSTGRES_DB"
            value = "leadflow"
          }

          env {
            name  = "POSTGRES_USER"
            value = "leadflow"
          }

          # A subfolder, because the mounted volume root can contain lost+found.
          env {
            name  = "PGDATA"
            value = "/var/lib/postgresql/data/pgdata"
          }

          env {
            name = "POSTGRES_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.db.metadata[0].name
                key  = "POSTGRES_PASSWORD"
              }
            }
          }

          readiness_probe {
            exec {
              command = ["pg_isready", "-U", "leadflow", "-d", "leadflow"]
            }

            initial_delay_seconds = 5
            period_seconds        = 5
          }

          resources {
            requests = {
              cpu    = "50m"
              memory = "128Mi"
            }

            limits = {
              memory = "512Mi"
            }
          }

          volume_mount {
            name       = "data"
            mount_path = "/var/lib/postgresql/data"
          }
        }
      }
    }

    # The data volume. k3s provides the "local-path" storage class, which is
    # the default, so no class needs to be named.
    volume_claim_template {
      metadata {
        name = "data"
      }

      spec {
        access_modes = ["ReadWriteOnce"]

        resources {
          requests = {
            storage = "1Gi"
          }
        }
      }
    }
  }
}
