# Authentication comes ONLY from the local OCI CLI config file
# (~/.oci/config, outside this repository). No tenancy/user/fingerprint/
# private key is ever written here.
#
# The region is a variable, but setup.ps1 always fills it with the
# tenancy's Home Region (the only region where Always Free compute can be
# created) and the provisioning loop refuses to run if it differs.
provider "oci" {
  config_file_profile = var.oci_config_profile
  region              = var.region
}
