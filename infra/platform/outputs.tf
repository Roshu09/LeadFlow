output "namespace" {
  description = "Namespace the apps are deployed into."
  value       = kubernetes_namespace_v1.leadflow.metadata[0].name
}

output "db_secret_name" {
  description = "Secret holding POSTGRES_PASSWORD and DATABASE_URL. The Helm chart references it by name."
  value       = kubernetes_secret_v1.db.metadata[0].name
}
