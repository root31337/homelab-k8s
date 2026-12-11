resource "proxmox_vm_qemu" "k8s_worker" {
  count                   = var.k8s_worker_nodes
  name                    = "${var.vm_name_prefix}-worker-${count.index + 1}"
  target_node             = var.proxmox_node_name
  clone                   = var.vm_template_name
  agent                   = 1
  cloudinit_cdrom_storage = var.vm_cloudinit_storage
  os_type                 = "cloud-init"
  cores                   = var.worker_node_cpu
  sockets                 = 1
  cpu                     = "host"
  memory                  = var.worker_node_memory
  scsihw                  = "virtio-scsi-pci"
  ipconfig0               = "ip=${var.ip_address_start}.${var.worker_node_ip_start + count.index}/${var.ip_address_cidr},gw=${var.ip_address_gateway}"
  ciuser                  = var.vm_user
  cipassword              = var.vm_password
  sshkeys                 = local.ssh_public_key
  qemu_os                 = "l26"
  clone_wait              = 60
  vmid                    = var.vm_start_id + 10 + count.index
  nameserver              = var.dns_servers
  onboot                  = true
  startup                 = "order=3,up=15"

  disks {
    scsi {
      scsi0 {
        disk {
          size    = var.worker_node_disk
          storage = var.vm_cloudinit_storage
        }
      }
    }
  }

  network {
    model  = "virtio"
    bridge = var.proxmox_bridge_name
  }

  # Добавляем таймаут
  timeouts {
    create = "10m"
  }

  lifecycle {
    ignore_changes = [
      vmid
    ]
  }
}