# No output exposes a secret -- there are none in this configuration
# (SSH auth is public-key only).

output "instance_display_name" {
  description = "Display name of the provisioned instance."
  value       = oci_core_instance.server.display_name
}

output "availability_domain" {
  description = "Availability Domain the instance was placed in."
  value       = oci_core_instance.server.availability_domain
}

output "instance_ocpus" {
  description = "OCPU count actually provisioned."
  value       = oci_core_instance.server.shape_config[0].ocpus
}

output "instance_memory_in_gbs" {
  description = "Memory (GB) actually provisioned."
  value       = oci_core_instance.server.shape_config[0].memory_in_gbs
}

output "lifecycle_state" {
  description = "Lifecycle state of the instance (e.g. PROVISIONING, RUNNING)."
  value       = oci_core_instance.server.state
}

output "public_ip" {
  description = "Public IPv4 of the instance, for SSH."
  value       = oci_core_instance.server.public_ip
}

output "private_ip" {
  description = "Private IPv4 of the instance."
  value       = oci_core_instance.server.private_ip
}
