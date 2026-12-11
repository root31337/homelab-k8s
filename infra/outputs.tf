output "k8s_master_ips" {
  value = concat(
    [for vm in proxmox_vm_qemu.k8s_master_main : vm.default_ipv4_address],
    [for vm in proxmox_vm_qemu.k8s_master : vm.default_ipv4_address]
  )
}

output "k8s_worker_ips" {
  value = [for vm in proxmox_vm_qemu.k8s_worker : vm.default_ipv4_address]
}

output "k8s_storage_ips" {
  value = [for vm in proxmox_vm_qemu.k8s_storage : vm.default_ipv4_address]
}

output "k8s_loadbalancer_ips" {
  value = [for vm in proxmox_vm_qemu.k8s_loadbalancer : vm.default_ipv4_address]
}

output "vm_user" {
  value = var.vm_user
}

output "ssh_private_key" {
  value     = local.ssh_private_key
  sensitive = true
}

output "cluster_setup_command" {
  value = <<-EOT
    To setup the Kubernetes cluster manually:
    ./scripts/setup-cluster.sh
  EOT
}
output "ip_address_start" {
  value = var.ip_address_start
}

output "load_balancer_ip" {
  value = var.load_balancer_ip
}

output "k8s_pod_network_cidr" {
  value = var.k8s_pod_network_cidr
}

output "metallb_ip_range" {
  value = var.metallb_ip_range
}

output "k8s_version" {
  value = var.k8s_version
}

output "cilium_version" {
  value = var.cilium_version
}

output "metallb_version" {
  value = var.metallb_version
}

output "cert_manager_email" {
  value = var.cert_manager_email
}

output "domain" {
  value = var.domain
}

output "dns_servers" {
  value = var.dns_servers
}

output "kubeconfig_path" {
  value = var.kubeconfig_path
}

output "first_master_ip" {
  value = try(proxmox_vm_qemu.k8s_master_main[0].default_ipv4_address, "")
}
