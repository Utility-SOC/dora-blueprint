variable "subscription_id" {
  description = "Use a dedicated subscription, never one holding anything else."
  type        = string
}

variable "location" {
  type    = string
  default = "northeurope"
}

variable "name_prefix" {
  type    = string
  default = "dora-blueprint"
}

variable "budget_monthly" {
  description = "In the subscription's billing currency."
  type        = number
  default     = 100
}

variable "budget_alert_email" {
  type = string
}

variable "budget_start_date" {
  description = "First day of a month, RFC 3339, e.g. 2027-01-01T00:00:00Z. Azure requires a current or future month."
  type        = string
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
