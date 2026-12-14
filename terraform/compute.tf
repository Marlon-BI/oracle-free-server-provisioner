# The single Always Free Ampere A1 instance. The shape is a `local`, never
# a variable. OCPU/memory are variables hard-capped by variables.tf's own
# validation blocks and re-checked here via `lifecycle.precondition` as a
# second, independent fail-closed layer. The provisioning loop adds a third
# layer by inspecting the saved plan before every apply.

resource "oci_core_instance" "server" {
  compartment_id      = local.compartment_id
  availability_domain = var.availability_domain
  display_name        = var.instance_display_name
  shape               = local.allowed_shape

  shape_config {
    ocpus         = var.instance_ocpus
    memory_in_gbs = var.instance_memory_in_gbs
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.public.id
    assign_public_ip = true
    display_name     = "${var.instance_display_name}-vnic"
  }

  source_details {
    source_type             = "image"
    source_id               = var.image_ocid
    boot_volume_size_in_gbs = var.boot_volume_size_in_gbs
  }

  metadata = {
    ssh_authorized_keys = trimspace(file(var.ssh_public_key_path))
  }

  # Top-level attribute (not inside launch_options): the OCI API rejects a
  # launch_options block that sets in-transit encryption without also
  # setting network_type ("400-InvalidParameter").
  is_pv_encryption_in_transit_enabled = true

  # Only Compute Instance Monitoring and Run Command are enabled; every
  # other Oracle Cloud Agent plugin is explicitly disabled.
  agent_config {
    is_management_disabled = false
    is_monitoring_disabled = false

    plugins_config {
      name          = "Compute Instance Monitoring"
      desired_state = "ENABLED"
    }
    plugins_config {
      name          = "Compute Instance Run Command"
      desired_state = "ENABLED"
    }
    plugins_config {
      name          = "Bastion"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Block Volume Management"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "OS Management Service Agent"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Custom Logs Monitoring"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Vulnerability Scanning"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Cloud Guard Workload Protection"
      desired_state = "DISABLED"
    }
  }

  freeform_tags = var.freeform_tags

  lifecycle {
    # Once the server exists, any plan that would destroy or replace it
    # fails instead of proceeding. Remove this line deliberately (and
    # knowingly) if you ever want `terraform destroy` to work.
    prevent_destroy = true

    # A newer Ubuntu image or a new SSH key in tfvars must never re-image
    # or replace a running server. Change them on the server itself.
    ignore_changes = [source_details, metadata]

    precondition {
      condition     = local.allowed_shape == "VM.Standard.A1.Flex"
      error_message = "Refused: shape must be VM.Standard.A1.Flex."
    }
    precondition {
      condition     = var.instance_ocpus <= local.free_max_ocpus && var.instance_memory_in_gbs <= local.free_max_memory_gbs
      error_message = "Refused: OCPU/memory exceed the Always Free A1 envelope (max 2 OCPU / 12 GB)."
    }
    precondition {
      condition     = length(var.availability_domains) == 0 || contains(var.availability_domains, var.availability_domain)
      error_message = "Refused: availability_domain is not one of the Availability Domains discovered in the Home Region."
    }
  }
}
