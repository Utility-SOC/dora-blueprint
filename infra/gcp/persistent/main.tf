# What outlives every cluster: state, write-once evidence, backups and the cost guardrail.

data "google_project" "current" {}

resource "google_project_service" "this" {
  for_each = toset([
    "cloudkms.googleapis.com", "compute.googleapis.com", "container.googleapis.com",
    "storage.googleapis.com", "iam.googleapis.com", "iamcredentials.googleapis.com",
    "sts.googleapis.com", "billingbudgets.googleapis.com", "cloudresourcemanager.googleapis.com",
  ])
  service            = each.key
  disable_on_destroy = false
}

# Key rings cannot be deleted, so a re-apply after destroy needs a new name_prefix or an import.
resource "google_kms_key_ring" "platform" {
  name       = var.name_prefix
  location   = var.region
  depends_on = [google_project_service.this]
}

resource "google_kms_crypto_key" "platform" {
  name            = "storage"
  key_ring        = google_kms_key_ring.platform.id
  rotation_period = "7776000s"
}

data "google_storage_project_service_account" "gcs" {
  depends_on = [google_project_service.this]
}

resource "google_kms_crypto_key_iam_member" "gcs" {
  crypto_key_id = google_kms_crypto_key.platform.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${data.google_storage_project_service_account.gcs.email_address}"
}

resource "google_storage_bucket" "this" {
  for_each                    = toset(["tfstate", "evidence", "backups"])
  name                        = "${var.name_prefix}-${data.google_project.current.number}-${each.key}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  encryption {
    default_kms_key_name = google_kms_crypto_key.platform.id
  }

  # A retention policy and object versioning are mutually exclusive on the evidence bucket.
  versioning {
    enabled = each.key != "evidence"
  }

  # Write-once evidence. Left unlocked so a lab can be removed; lock it for real retention.
  dynamic "retention_policy" {
    for_each = each.key == "evidence" ? [1] : []
    content {
      retention_period = var.evidence_retention_days * 86400
    }
  }

  depends_on = [google_kms_crypto_key_iam_member.gcs]
}

resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account
  display_name    = "${var.name_prefix}-monthly"

  budget_filter {
    projects = ["projects/${data.google_project.current.number}"]
  }

  amount {
    specified_amount {
      units = tostring(var.budget_monthly)
    }
  }

  threshold_rules {
    threshold_percent = 0.8
  }

  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  depends_on = [google_project_service.this]
}

# Optional GitHub OIDC (workload identity federation): no stored keys.
# Risk acceptance: standing up GKE with its IAM bindings needs broad project roles. Compensating:
# only the `cloud-lab` environment of one repository can use them, in a project holding only this lab.
resource "google_iam_workload_identity_pool" "github" {
  count                     = var.github_repository == "" ? 0 : 1
  workload_identity_pool_id = "${var.name_prefix}-github"
  depends_on                = [google_project_service.this]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  count                              = var.github_repository == "" ? 0 : 1
  workload_identity_pool_id          = google_iam_workload_identity_pool.github[0].workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  attribute_condition                = "assertion.sub == \"repo:${var.github_repository}:environment:cloud-lab\""
  attribute_mapping = {
    "google.subject" = "assertion.sub"
  }

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "github" {
  count      = var.github_repository == "" ? 0 : 1
  account_id = "${var.name_prefix}-deploy"
}

resource "google_project_iam_member" "github" {
  for_each = var.github_repository == "" ? toset([]) : toset([
    "roles/container.admin", "roles/compute.networkAdmin", "roles/iam.serviceAccountAdmin",
    "roles/iam.serviceAccountUser", "roles/resourcemanager.projectIamAdmin", "roles/storage.admin",
  ])
  project = var.project_id
  role    = each.key
  member  = "serviceAccount:${google_service_account.github[0].email}"
}

resource "google_service_account_iam_member" "github" {
  count              = var.github_repository == "" ? 0 : 1
  service_account_id = google_service_account.github[0].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github[0].name}/*"
}
