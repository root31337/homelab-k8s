locals {
  # Paths come from variables (see variables.tf / prod.tfvars) — nothing is
  # hardcoded to a particular workstation layout.
  ssh_public_key  = file(var.ssh_public_key_path)
  ssh_private_key = file(var.ssh_private_key_path)
}
