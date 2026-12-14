variable "project_id" {
  type = string
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "name" {
  description = "Cluster name, at most 20 characters. Distinct names allow several labs at once."
  type        = string
  default     = "dora-lab"
}

variable "name_prefix" {
  type    = string
  default = "dora-blueprint"
}

variable "backups_bucket" {
  description = "From the persistent stack's backups_bucket output."
  type        = string
}

variable "node_machine_type" {
  type    = string
  default = "e2-standard-4"
}

variable "admin_cidrs" {
  description = "CIDRs allowed to reach the Kubernetes API. No default on purpose."
  type        = list(string)
}

variable "expires_at_epoch" {
  description = "Unix time of teardown. GCP labels cannot hold an RFC 3339 timestamp."
  type        = string

  validation {
    condition     = can(regex("^\\d+$", var.expires_at_epoch))
    error_message = "expires_at_epoch must be digits only."
  }
}
