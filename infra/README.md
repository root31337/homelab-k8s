# infra — от Proxmox до kubeconfig

Инфраструктурный слой: **создание и настройка нод и самого кластера**. Всё, что начинается после появления `kubeconfig`, живёт в соседнем каталоге [`../apps/`](../apps/).

## Что внутри

| Каталог / файл | Назначение |
|---|---|
| `*.tf` + `.terraform.lock.hcl` | Terraform → создание Proxmox VM (3 master / 6 worker / 3 storage по умолчанию) |
| `configurations/prod.tfvars.example` | Пример конфигурации; реальный `prod.tfvars` — gitignored |
| `generate_inventory.sh` | Генерация Ansible-инвентаря **и** общих переменных (`zz_generated.yml`) из `terraform output` |
| `scripts/` | Подготовка и обслуживание нод: `setup-cluster.sh`, `pve-host-prep.sh`, `pve-host-ksm.sh`, `pve-ntp-server.sh`, `fix-kubeadm.sh` |
| `scripts/systemd/` | systemd-юниты (напр. `kubernetes-backup`) |
| `scripts/backup|restore|check|cleanup-cluster.sh` | Обслуживание кластера |
| `ansible/playbooks/` | Конфигурация нод: `node_dns.yml`, `node_hosts.yml`, `node_journald.yml`, `node_ntp.yml`, `control_plane_*.yml` |
| `ansible/inventory/inventory.tpl` | Шаблон инвентаря |
| `ansible/group_vars/all/base.yml` | Структурные константы и плейсхолдеры |
| `ansible/group_vars/all/zz_generated.yml.example` | Пример сгенерированных переменных (реальный файл — gitignored) |
| `assets/` | `joinExtractor.py` (join-токены), `metallb-config.yaml` |

## Быстрый старт

```bash
cp configurations/prod.tfvars.example configurations/prod.tfvars
$EDITOR configurations/prod.tfvars          # Proxmox, сеть, домен, пути к SSH-ключам

terraform init
terraform plan  -var-file=configurations/prod.tfvars
terraform apply -var-file=configurations/prod.tfvars

./generate_inventory.sh                     # инвентарь + zz_generated.yml для infra и apps
./scripts/setup-cluster.sh                  # bootstrap кластера + экспорт kubeconfig
```

## Переменные

- **Источник истины** — `configurations/prod.tfvars` (не в git; шаблон — `prod.tfvars.example`).
- Terraform отдаёт значения через `outputs.tf` (`domain`, `dns_servers`, `metallb_ip_range`, `kubeconfig_path`, `first_master_ip`, версии…).
- `generate_inventory.sh` превращает их в `ansible/group_vars/all/zz_generated.yml` для **обоих** слоёв.
- `group_vars/all/base.yml` содержит только структурные константы и безопасные плейсхолдеры, которые перекрываются сгенерированным файлом.

## Безопасность

- Terraform-состояние, `*.tfvars`, SSH-ключи и vault-файлы — в `.gitignore`.
- Реальные адреса и «отпечатки развёртывания» (`etc-hosts.txt`, `osiris/`) — не IaC и не коммитятся.
