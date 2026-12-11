resource "proxmox_vm_qemu" "k8s_master" {
  count                   = max(var.k8s_master_nodes - 1, 0)
  name                    = "${var.vm_name_prefix}-master-${count.index + 2}"
  target_node             = var.proxmox_node_name
  clone                   = var.vm_template_name
  agent                   = 1
  cloudinit_cdrom_storage = var.vm_cloudinit_storage
  os_type                 = "cloud-init"
  cores                   = var.master_node_cpu
  sockets                 = 1
  cpu                     = "host"
  memory                  = var.master_node_memory
  scsihw                  = "virtio-scsi-pci"
  ipconfig0               = "ip=${var.ip_address_start}.${var.master_node_ip_start + 1 + count.index}/${var.ip_address_cidr},gw=${var.ip_address_gateway}"
  ciuser                  = var.vm_user
  cipassword              = var.vm_password
  sshkeys                 = local.ssh_public_key
  qemu_os                 = "l26"
  clone_wait              = 30
  vmid                    = var.vm_start_id + 2 + count.index
  nameserver              = var.dns_servers
  onboot                  = true
  startup                 = "order=1,up=30"

  disks {
    scsi {
      scsi0 {
        disk {
          size    = var.master_node_disk
          storage = var.vm_cloudinit_storage
        }
      }
    }
  }

  network {
    model  = "virtio"
    bridge = var.proxmox_bridge_name
  }

  lifecycle {
    ignore_changes = [
      vmid,
    ]
  }
}