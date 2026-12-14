variable "project_id" {
  description = "Use a dedicated project, never one holding anything else."
  type        = string
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "name_prefix" {
  type    = string
  default = "dora-blueprint"
}

variable "billing_account" {
  description = "Billing account ID, for the budget alert."
  type        = string
}

variable "budget_monthly" {
  description = "Whole units of the billing account's currency."
  type        = number
  default     = 100
}

variable "evidence_retention_days" {
  type    = number
  default = 365
}

variable "github_repository" {
  description = "owner/repo allowed to deploy via OIDC. Empty skips it."
  type        = string
  default     = ""
}
