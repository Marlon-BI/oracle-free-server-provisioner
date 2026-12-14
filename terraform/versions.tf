# Pinned Terraform/provider versions. The configuration is a single
# Always Free Ampere A1 instance plus the minimal network it needs.

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 6.0"
    }
  }
}
