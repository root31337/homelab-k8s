# homelab-k8s

Домашний Kubernetes-кластер на **Proxmox VE**, целиком описанный как код: Terraform создаёт виртуальные машины, Ansible настраивает ноды и кластер, Helm/манифесты разворачивают приложения.

Репозиторий разделён на два слоя, у каждого — свой вход и своя зона ответственности:

| Слой | Что делает | Точка входа |
|---|---|---|
| [`infra/`](infra/) | Proxmox VM → готовый `kubeconfig`: Terraform, подготовка нод, bootstrap кластера | `infra/generate_inventory.sh` |
| [`apps/`](apps/) | Всё поверх кластера: Helm-релизы и raw-манифесты (monitoring, ingress, GitOps, БД, security…) | `apps/ansible/k8s_apps.yml` |

Граница слоёв проходит по моменту появления `kubeconfig`: до него и вокруг него — `infra/`, работа с живым кластером (`kubectl`, Helm) — `apps/`.

---

## Единый источник истины

Реальная конфигурация хранится **только** в `infra/configurations/prod.tfvars` (в git не попадает). Оба слоя читают значения оттуда — никакого хардкода топологии в коде:

```
infra/configurations/prod.tfvars        (gitignored — единственный источник)
              │  terraform apply
              ▼
        terraform output -json
              │  infra/generate_inventory.sh
              ▼
infra/ansible/group_vars/all/zz_generated.yml   (gitignored)
apps/ansible/group_vars/all/zz_generated.yml    (gitignored)
              │
              ├──▶ infra playbooks  (node_*, control_plane_*)
              └──▶ apps playbook    (k8s_apps.yml)
```

- В git лежат только шаблоны и плейсхолдеры (`example.com`, `10.0.0.x`, `CHANGE_ME`).
- Сгенерированные файлы перечислены в `.gitignore`; в репозитории — их `.example`-версии.

---

## Быстрый старт

### 1. Инфраструктура

```bash
cd infra
cp configurations/prod.tfvars.example configurations/prod.tfvars
$EDITOR configurations/prod.tfvars          # реальные значения: Proxmox, сеть, домен, SSH-ключи

terraform init
terraform plan  -var-file=configurations/prod.tfvars
terraform apply -var-file=configurations/prod.tfvars

./generate_inventory.sh                     # инвентарь + общие переменные для обоих слоёв
./scripts/setup-cluster.sh                  # bootstrap кластера и экспорт kubeconfig
```

### 2. Приложения

```bash
cd apps
ansible-playbook ansible/k8s_apps.yml --vault-password-file ~/.vault-password

# только выбранное приложение
ansible-playbook ansible/k8s_apps.yml -t monitoring --vault-password-file ~/.vault-password
```

Каждое приложение включается флагом `<app>_enabled` в `apps/ansible/roles/k8s_apps/defaults/main.yml`.

---

## Требования

- Proxmox VE с подготовленным cloud-init шаблоном VM;
- Terraform ≥ 1.5, Ansible ≥ 2.15, `kubectl`, Helm;
- Linux/macOS на машине управления, SSH-ключ для доступа к нодам.

---

## Безопасность

- `prod.tfvars`, Terraform state, SSH-ключи, vault-файлы и `vault-credentials.txt` — в `.gitignore`.
- Секреты приложений — Ansible Vault; в репозитории только `*.yml.example` с именами ключей и `CHANGE_ME`.
- Перед публикацией форка проверьте: `git ls-files | grep -iE "vault|secret|credential|id_rsa"`.

---

## Происхождение / Attribution

Проект вырос из открытых наработок и использует их идеи и структуру:

- **База и развитие** — [root31337/terraform-ansible-k8s-proxmox-homelab](https://github.com/root31337/terraform-ansible-k8s-proxmox-homelab) — исходная структура Terraform + Ansible для Kubernetes на Proxmox.
- **Шаблон VM (cloud-init)** — [root31337/root31337-Proxmox-cloudinit-imager](https://github.com/root31337/root31337-Proxmox-cloudinit-imager) — сборка cloud-init-образа, на котором основан `vm_template_name`.

Спасибо авторам за открытый код, на котором можно учиться и строить своё.

---

## Лицензия

MIT — используйте, форкайте и адаптируйте под свою лабораторию.
