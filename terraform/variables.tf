# Fail-closed invariants. Deliberately NOT variables: a wrong tfvars value
# must never be able to move this configuration off Always Free territory.
#
# Always Free Ampere A1 allotment (Oracle docs, "Always Free Resources"):
# 1,500 OCPU-hours and 9,000 GB-hours per month, equivalent to 2 OCPUs and
# 12 GB of memory in total across ALL A1 instances in the tenancy. The
# provisioning loop also subtracts what the tenancy already uses.
locals {
  allowed_shape       = "VM.Standard.A1.Flex"
  free_max_ocpus      = 2
  free_max_memory_gbs = 12
  free_max_storage_gb = 200
}

variable "oci_config_profile" {
  description = "Profile name inside the local ~/.oci/config file. Never a credential value itself."
  type        = string
  default     = "DEFAULT"
}

variable "region" {
  description = "Tenancy Home Region identifier (e.g. us-ashburn-1, sa-saopaulo-1, sa-vinhedo-1). Filled by setup.ps1."
  type        = string

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+-[0-9]+$", var.region))
    error_message = "region must be an OCI region identifier such as us-ashburn-1 or sa-saopaulo-1."
  }
}

variable "tenancy_ocid" {
  description = "Tenancy OCID (root compartment). Read from ~/.oci/config by setup.ps1."
  type        = string

  validation {
    condition     = can(regex("^ocid1\\.tenancy\\.", var.tenancy_ocid))
    error_message = "tenancy_ocid must be a tenancy OCID (ocid1.tenancy....)."
  }
}

variable "compartment_ocid" {
  description = "Existing compartment for the resources. Defaults to the tenancy root compartment when empty. This configuration never creates a compartment."
  type        = string
  default     = ""

  validation {
    condition     = var.compartment_ocid == "" || can(regex("^ocid1\\.(compartment|tenancy)\\.", var.compartment_ocid))
    error_message = "compartment_ocid must be empty or a compartment/tenancy OCID."
  }
}

variable "availability_domains" {
  description = "Availability Domain names discovered in the Home Region. The loop rotates through them."
  type        = list(string)
  default     = []
}

variable "availability_domain" {
  description = "Availability Domain name for THIS apply. The loop overrides it on every attempt."
  type        = string

  validation {
    condition     = length(var.availability_domain) > 0
    error_message = "availability_domain must not be empty."
  }
}

variable "image_ocid" {
  description = "Canonical Ubuntu 24.04 aarch64 platform image OCID for the Home Region. Selected by setup.ps1 and then kept fixed."
  type        = string

  validation {
    condition     = can(regex("^ocid1\\.image\\.", var.image_ocid))
    error_message = "image_ocid must be an image OCID (ocid1.image....)."
  }
}

variable "instance_ocpus" {
  description = "OCPUs for the VM.Standard.A1.Flex instance (1 or 2). Hard-capped at the Always Free aggregate allotment."
  type        = number
  default     = 2

  validation {
    condition     = var.instance_ocpus >= 1 && var.instance_ocpus <= 2 && floor(var.instance_ocpus) == var.instance_ocpus
    error_message = "instance_ocpus must be 1 or 2. Above 2 exceeds the Always Free A1 allotment and is refused."
  }
}

variable "instance_memory_in_gbs" {
  description = "Memory (GB) for the instance. Hard-capped at the Always Free aggregate allotment of 12 GB."
  type        = number
  default     = 12

  validation {
    condition     = var.instance_memory_in_gbs >= 1 && var.instance_memory_in_gbs <= 12
    error_message = "instance_memory_in_gbs must be between 1 and 12. Above 12 exceeds the Always Free A1 allotment and is refused."
  }
}

variable "boot_volume_size_in_gbs" {
  description = "Optional boot volume size. null keeps the image default (about 47-50 GB). Boot + block volumes share a 200 GB Always Free allotment."
  type        = number
  default     = null

  validation {
    condition     = var.boot_volume_size_in_gbs == null ? true : (var.boot_volume_size_in_gbs >= 50 && var.boot_volume_size_in_gbs <= 200)
    error_message = "boot_volume_size_in_gbs must be null or between 50 and 200."
  }
}

variable "instance_display_name" {
  description = "Display name of the compute instance. Also used for duplicate detection."
  type        = string
  default     = "free-arm-server"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$", var.instance_display_name))
    error_message = "instance_display_name must be 1-63 characters: letters, digits, dot, underscore or hyphen."
  }
}

variable "ssh_public_key_path" {
  description = "Local path to the SSH PUBLIC key (never the private key). Path only; no key material lives in this repository."
  type        = string

  validation {
    condition     = can(file(var.ssh_public_key_path)) && !can(regex("(?i)private", var.ssh_public_key_path)) && can(regex("^(ssh-ed25519|ssh-rsa|ecdsa-sha2-)", trimspace(file(var.ssh_public_key_path))))
    error_message = "ssh_public_key_path must point to a readable OpenSSH PUBLIC key file (ssh-ed25519/ssh-rsa/ecdsa), and its path must not contain the word 'private'."
  }
}

variable "admin_ssh_cidr" {
  description = "CIDR allowed to reach port 22. Must be specific (usually your public IP /32). 0.0.0.0/0 is refused."
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_ssh_cidr, 0)) && !contains(["0.0.0.0/0", "::/0"], var.admin_ssh_cidr) && tonumber(split("/", var.admin_ssh_cidr)[1]) >= 8
    error_message = "admin_ssh_cidr must be a valid, specific CIDR (prefix /8 or narrower, normally /32). Opening SSH to the whole internet is refused."
  }
}

variable "name_prefix" {
  description = "Prefix for network resource display names."
  type        = string
  default     = "free-server"
}

variable "vcn_cidr" {
  description = "CIDR block for the VCN."
  type        = string
  default     = "10.0.0.0/16"
}

variable "subnet_cidr" {
  description = "CIDR block for the public subnet."
  type        = string
  default     = "10.0.1.0/24"
}

variable "freeform_tags" {
  description = "Freeform tags applied to every resource, to make it easy to audit what this configuration owns."
  type        = map(string)
  default = {
    managed-by = "oracle-free-server-provisioner"
  }
}

locals {
  compartment_id = var.compartment_ocid != "" ? var.compartment_ocid : var.tenancy_ocid
}
