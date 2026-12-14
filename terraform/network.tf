# Minimal network for the single instance: VCN, Internet Gateway, route
# table, security list and one public subnet. Basic networking carries no
# separate charge. Only SSH (port 22) is opened, and only to
# var.admin_ssh_cidr -- never 0.0.0.0/0. HTTP/HTTPS are not opened here.

resource "oci_core_vcn" "main" {
  compartment_id = local.compartment_id
  display_name   = "${var.name_prefix}-vcn"
  cidr_blocks    = [var.vcn_cidr]
  dns_label      = "freevcn"
  freeform_tags  = var.freeform_tags
}

resource "oci_core_internet_gateway" "main" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.name_prefix}-igw"
  enabled        = true
  freeform_tags  = var.freeform_tags
}

resource "oci_core_route_table" "public" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.name_prefix}-public-rt"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.main.id
  }

  freeform_tags = var.freeform_tags
}

resource "oci_core_security_list" "public" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.name_prefix}-public-sl"

  egress_security_rules {
    destination      = "0.0.0.0/0"
    destination_type = "CIDR_BLOCK"
    protocol         = "all"
    description      = "Outbound traffic (package installs, updates)."
  }

  ingress_security_rules {
    source      = var.admin_ssh_cidr
    source_type = "CIDR_BLOCK"
    protocol    = "6" # TCP
    description = "SSH from the administrator's address only -- never 0.0.0.0/0."

    tcp_options {
      min = 22
      max = 22
    }
  }

  freeform_tags = var.freeform_tags
}

resource "oci_core_subnet" "public" {
  compartment_id             = local.compartment_id
  vcn_id                     = oci_core_vcn.main.id
  display_name               = "${var.name_prefix}-public-subnet"
  cidr_block                 = var.subnet_cidr
  dns_label                  = "public"
  route_table_id             = oci_core_route_table.public.id
  security_list_ids          = [oci_core_security_list.public.id]
  prohibit_public_ip_on_vnic = false

  freeform_tags = var.freeform_tags
}
