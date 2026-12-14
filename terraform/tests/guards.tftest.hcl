# Offline tests for the fail-closed guards. mock_provider replaces the OCI
# provider entirely: no credentials are read and no Oracle API is called.
# Run with: terraform -chdir=terraform test

mock_provider "oci" {}

variables {
  region               = "us-ashburn-1"
  tenancy_ocid         = "ocid1.tenancy.oc1..aaaaaaaaexampleexample"
  availability_domains = ["Abcd:US-ASHBURN-AD-1", "Abcd:US-ASHBURN-AD-2"]
  availability_domain  = "Abcd:US-ASHBURN-AD-1"
  image_ocid           = "ocid1.image.oc1.iad.aaaaaaaaexampleexample"
  ssh_public_key_path  = "tests/fixtures/test_key.pub"
  admin_ssh_cidr       = "203.0.113.10/32"
}

run "free_tier_defaults_plan" {
  command = plan

  assert {
    condition     = oci_core_instance.server.shape == "VM.Standard.A1.Flex"
    error_message = "Shape must be VM.Standard.A1.Flex."
  }
  assert {
    condition     = oci_core_instance.server.shape_config[0].ocpus == 2 && oci_core_instance.server.shape_config[0].memory_in_gbs == 12
    error_message = "Default must be 2 OCPU / 12 GB."
  }
  assert {
    condition     = alltrue([for r in oci_core_security_list.public.ingress_security_rules : r.source == "203.0.113.10/32"])
    error_message = "SSH must be restricted to admin_ssh_cidr."
  }
}

run "fallback_tier_1_4_plans" {
  command = plan
  variables {
    instance_ocpus         = 1
    instance_memory_in_gbs = 4
  }
}

run "refuses_more_than_2_ocpus" {
  command = plan
  variables {
    instance_ocpus = 4
  }
  expect_failures = [var.instance_ocpus]
}

run "refuses_more_than_12_gb" {
  command = plan
  variables {
    instance_memory_in_gbs = 24
  }
  expect_failures = [var.instance_memory_in_gbs]
}

run "refuses_ssh_open_to_world" {
  command = plan
  variables {
    admin_ssh_cidr = "0.0.0.0/0"
  }
  expect_failures = [var.admin_ssh_cidr]
}

run "refuses_unknown_availability_domain" {
  command = plan
  variables {
    availability_domain = "Abcd:US-ASHBURN-AD-9"
  }
  expect_failures = [oci_core_instance.server]
}

run "refuses_private_key_path" {
  command = plan
  variables {
    ssh_public_key_path = "tests/fixtures/private_key_missing"
  }
  expect_failures = [var.ssh_public_key_path]
}

run "refuses_boot_volume_above_free_storage" {
  command = plan
  variables {
    boot_volume_size_in_gbs = 500
  }
  expect_failures = [var.boot_volume_size_in_gbs]
}

run "refuses_invalid_tenancy" {
  command = plan
  variables {
    tenancy_ocid = "ocid1.user.oc1..aaaaaaaaexample"
  }
  expect_failures = [var.tenancy_ocid]
}
