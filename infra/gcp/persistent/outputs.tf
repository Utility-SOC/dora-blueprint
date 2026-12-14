output "state_bucket" {
  value = google_storage_bucket.this["tfstate"].name
}

output "backups_bucket" {
  value = google_storage_bucket.this["backups"].name
}

output "region" {
  value = var.region
}

output "github_service_account" {
  value = try(google_service_account.github[0].email, "")
}

output "github_provider" {
  value = try(google_iam_workload_identity_pool_provider.github[0].name, "")
}
