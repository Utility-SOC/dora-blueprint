# What outlives every cluster: state, write-once evidence, backups and the cost guardrail.

data "azurerm_subscription" "current" {}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "persistent" {
  name     = "${var.name_prefix}-persistent"
  location = var.location
}

# Storage account names are global, lowercase and at most 24 characters.
resource "azurerm_storage_account" "platform" {
  name                              = substr("${replace(var.name_prefix, "-", "")}${replace(var.subscription_id, "-", "")}", 0, 24)
  resource_group_name               = azurerm_resource_group.persistent.name
  location                          = var.location
  account_tier                      = "Standard"
  account_replication_type          = "ZRS"
  min_tls_version                   = "TLS1_2"
  allow_nested_items_to_be_public   = false
  shared_access_key_enabled         = false
  infrastructure_encryption_enabled = true

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 30
    }
  }
}

resource "azurerm_role_assignment" "operator_blobs" {
  scope                = azurerm_storage_account.platform.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_storage_container" "this" {
  for_each              = toset(["tfstate", "evidence", "backups"])
  name                  = each.key
  storage_account_id    = azurerm_storage_account.platform.id
  container_access_type = "private"
}

# Write-once evidence. Left unlocked so a lab can be removed; lock it for real retention.
resource "azurerm_storage_container_immutability_policy" "evidence" {
  storage_container_resource_manager_id = azurerm_storage_container.this["evidence"].id
  immutability_period_in_days           = var.evidence_retention_days
  protected_append_writes_all_enabled   = false
}

resource "azurerm_consumption_budget_subscription" "monthly" {
  name            = "${var.name_prefix}-monthly"
  subscription_id = data.azurerm_subscription.current.id
  amount          = var.budget_monthly
  time_grain      = "Monthly"

  time_period {
    start_date = var.budget_start_date
  }

  notification {
    operator       = "GreaterThan"
    threshold      = 80
    contact_emails = [var.budget_alert_email]
  }
}

# Optional GitHub OIDC identity: no stored secrets.
# Risk acceptance: creating a cluster with role assignments needs Contributor plus User Access
# Administrator on the subscription. Compensating: only the `cloud-lab` environment can use it,
# and the subscription should hold nothing but this lab.
resource "azurerm_user_assigned_identity" "github" {
  count               = var.github_repository == "" ? 0 : 1
  name                = "${var.name_prefix}-github-deploy"
  resource_group_name = azurerm_resource_group.persistent.name
  location            = var.location
}

resource "azurerm_federated_identity_credential" "github" {
  count               = var.github_repository == "" ? 0 : 1
  name                = "github-cloud-lab"
  resource_group_name = azurerm_resource_group.persistent.name
  parent_id           = azurerm_user_assigned_identity.github[0].id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = "repo:${var.github_repository}:environment:cloud-lab"
}

resource "azurerm_role_assignment" "github" {
  for_each             = var.github_repository == "" ? toset([]) : toset(["Contributor", "User Access Administrator", "Storage Blob Data Contributor"])
  scope                = data.azurerm_subscription.current.id
  role_definition_name = each.key
  principal_id         = azurerm_user_assigned_identity.github[0].principal_id
}
