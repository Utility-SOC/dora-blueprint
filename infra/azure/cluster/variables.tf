variable "subscription_id" {
  type = string
}

variable "location" {
  type    = string
  default = "northeurope"
}

variable "name" {
  description = "Cluster name. Distinct names allow several labs at once."
  type        = string
  default     = "dora-lab"
}

variable "name_prefix" {
  type    = string
  default = "dora-blueprint"
}

variable "backups_container_id" {
  description = "From the persistent stack's backups_container_id output."
  type        = string
}

variable "kubernetes_version" {
  description = "Leave null for the region's default; the newest minor is not offered everywhere."
  type        = string
  default     = null
}

variable "node_vm_size" {
  type    = string
  default = "Standard_D4s_v5"
}

variable "node_count" {
  type    = number
  default = 3
}

variable "admin_cidrs" {
  description = "CIDRs allowed to reach the Kubernetes API. No default on purpose."
  type        = list(string)
}

variable "admin_group_object_ids" {
  description = "Entra ID groups given cluster-admin."
  type        = list(string)
  default     = []
}

variable "expires_at" {
  description = "RFC 3339 UTC teardown time, tagged on the cluster for the reaper."
  type        = string

  validation {
    condition     = can(regex("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$", var.expires_at))
    error_message = "expires_at must look like 2026-10-27T18:00:00Z."
  }
}
