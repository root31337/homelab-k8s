resource "null_resource" "generate_inventory" {
  depends_on = [
    proxmox_vm_qemu.k8s_loadbalancer,
    proxmox_vm_qemu.k8s_master_main,
    proxmox_vm_qemu.k8s_master,
    proxmox_vm_qemu.k8s_worker,
    proxmox_vm_qemu.k8s_storage
  ]

  triggers = {
    vm_ips = join(",", concat(
      proxmox_vm_qemu.k8s_master_main[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_master[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_worker[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_storage[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_loadbalancer[*].default_ipv4_address
    ))
    # MAC-адреса автогенерируются Proxmox при создании VM и меняются при её
    # пересоздании (в отличие от статичных IP). Это единственный надёжный
    # триггер перезапуска при rebuild любой ноды кластера.
    mac_addresses = join(",", concat(
      proxmox_vm_qemu.k8s_master_main[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_master[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_worker[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_storage[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_loadbalancer[*].network[0].macaddr
    ))
  }

  provisioner "local-exec" {
    command = "chmod +x ${path.module}/generate_inventory.sh && ${path.module}/generate_inventory.sh"
  }
}

resource "null_resource" "setup_cluster" {
  depends_on = [null_resource.generate_inventory]

  triggers = {
    vm_ips = join(",", concat(
      proxmox_vm_qemu.k8s_master_main[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_master[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_worker[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_storage[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_loadbalancer[*].default_ipv4_address
    ))
    # см. комментарий в generate_inventory
    mac_addresses = join(",", concat(
      proxmox_vm_qemu.k8s_master_main[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_master[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_worker[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_storage[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_loadbalancer[*].network[0].macaddr
    ))
  }

  provisioner "local-exec" {
    command = "chmod +x ${path.module}/scripts/setup-cluster.sh && ${path.module}/scripts/setup-cluster.sh"
    environment = {
      MASTER_IPS           = join(" ", concat(proxmox_vm_qemu.k8s_master_main[*].default_ipv4_address, proxmox_vm_qemu.k8s_master[*].default_ipv4_address))
      WORKER_IPS           = join(" ", proxmox_vm_qemu.k8s_worker[*].default_ipv4_address)
      STORAGE_IPS          = join(" ", proxmox_vm_qemu.k8s_storage[*].default_ipv4_address)
      LB_IP                = one(proxmox_vm_qemu.k8s_loadbalancer[*].default_ipv4_address)
      POD_NETWORK          = var.k8s_pod_network_cidr
      METALLB_RANGE        = var.metallb_ip_range
      K8S_VERSION          = var.k8s_version
      CILIUM_VERSION       = var.cilium_version
      METALLB_VERSION      = var.metallb_version
      CERT_EMAIL           = var.cert_manager_email
      CLOUDFLARE_API_TOKEN = var.cloudflare_api_token
      LONGHORN_VERSION     = var.longhorn_version
      TRAEFIK_VERSION      = var.traefik_version
      VM_USER              = var.vm_user
    }
  }
}

resource "null_resource" "deploy_apps" {
  count = var.apps_enabled ? 1 : 0

  depends_on = [null_resource.setup_cluster]

  triggers = {
    vm_ips = join(",", concat(
      proxmox_vm_qemu.k8s_master_main[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_master[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_worker[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_storage[*].default_ipv4_address,
      proxmox_vm_qemu.k8s_loadbalancer[*].default_ipv4_address
    ))
    # см. комментарий в generate_inventory
    mac_addresses = join(",", concat(
      proxmox_vm_qemu.k8s_master_main[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_master[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_worker[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_storage[*].network[0].macaddr,
      proxmox_vm_qemu.k8s_loadbalancer[*].network[0].macaddr
    ))
    # Ротация Cloudflare-токена (или смена домена / ACME-почты) должна
    # перезапускать ansible-прогон, иначе secret cloudflare-api-token и
    # ClusterIssuer letsencrypt-prod останутся со старым значением.
    #
    # nonsensitive() обязателен: null_resource.triggers не поддерживает
    # sensitive-значения — провайдер падает с "inconsistent values for
    # sensitive attribute". В state попадает только sha256 (не сам токен).
    cloudflare_token_sha256 = nonsensitive(sha256(var.cloudflare_api_token))
    domain                  = var.domain
    cert_manager_email      = var.cert_manager_email
  }

  provisioner "local-exec" {
    command = "ansible-playbook -i ${path.module}/ansible/inventory/k8s_inventory.ini ${path.module}/ansible/playbooks/k8s_apps.yml --extra-vars \"domain=${var.domain}\" --vault-password-file ${var.vault_password_file} 2>&1 | tee /tmp/ansible-k8s-apps.log"
    environment = {
      DOMAIN                    = var.domain
      ANSIBLE_HOST_KEY_CHECKING = "False"
      # Секреты передаются через окружение (не через --extra-vars),
      # чтобы токен не попадал в список процессов и в логи Terraform.
      CLOUDFLARE_API_TOKEN = var.cloudflare_api_token
      CERT_MANAGER_EMAIL   = var.cert_manager_email
      # ansible-playbook запускается из корня проекта, где нет ansible.cfg
      # (Ansible не ищет его в подкаталогах), поэтому без явного указания
      # роли ищутся в ansible/playbooks/roles/ вместо реального ansible/roles/.
      ANSIBLE_CONFIG     = "${path.module}/ansible/ansible.cfg"
      ANSIBLE_ROLES_PATH = "${path.module}/ansible/roles"
    }
  }
}

