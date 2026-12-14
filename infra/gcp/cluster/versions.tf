terraform {
  required_version = ">= 1.10"

  backend "gcs" {}

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "7.46.2"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}
