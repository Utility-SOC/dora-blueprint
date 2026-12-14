output "storage_account" {
  value = azurerm_storage_account.platform.name
}

output "resource_group" {
  value = azurerm_resource_group.persistent.name
}

output "location" {
  value = var.location
}

output "backups_container_id" {
  value = azurerm_storage_container.this["backups"].id
}

output "github_client_id" {
  value = try(azurerm_user_assigned_identity.github[0].client_id, "")
}
