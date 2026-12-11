# apps — приложения поверх готового кластера

Прикладной слой: **всё, что разворачивается на уже работающем кластере** через Helm и raw-манифесты. Создание нод и кластера — в соседнем каталоге [`../infra/`](../infra/).

> Playbook выполняется на `localhost` (`connection: local`) — нужен рабочий `kubeconfig` (его экспортирует `setup-cluster.sh` из `infra/`).

## Что внутри

| Каталог / файл | Назначение |
|---|---|
| `ansible/roles/k8s_apps/` | Единственная роль всех деплоев |
| ├ `tasks/*.yml` | `00-node-labels` → `14-ai-agent`: каждый деплой отдельным шагом |
| ├ `templates/*.j2` | Шаблоны манифестов (вкл. `enduser.yml.j2` — источник истины для `vars/enduser.yml`) |
| ├ `defaults/main.yml` | Enable-флаги, namespaces, дефолты |
| ├ `files/` | Дашборды, kyverno-политики, traefik-манифесты, helm-charts |
| └ `vars/*.yml` | Конфиги приложений (часть — vault-зашифрована, см. ниже) |
| `ansible/k8s_apps.yml` | Вход деплоя (localhost) |
| `ansible/group_vars/all/` | `base.yml` (плейсхолдеры) + `zz_generated.yml` (генерируется из `infra`) |
| `k8s-manifests/` | Raw-манифесты приложений (ai-devops, gateway, portal, …) |
| `apps/` | app-переменные (`apps.tfvars`), `cloudflare-issuer.yaml` |
| `k8up-schedule.yaml` | Расписание бэкапов k8up |

## Быстрый старт

```bash
# Полный деплой всех включённых приложений
ansible-playbook ansible/k8s_apps.yml --vault-password-file ~/.vault-password

# Только выбранные приложения
ansible-playbook ansible/k8s_apps.yml -t ai_agent --vault-password-file ~/.vault-password

# Переопределение флагов
ansible-playbook ansible/k8s_apps.yml -e "gitlab_enabled=false keycloak_enabled=true"
```

Каждое приложение включается/выключается флагом `<app>_enabled` в `defaults/main.yml`.

## Откуда берутся переменные

`schema` значений общая с инфраструктурой: `domain`, `metallb_ip_range`, `kubeconfig_path`, `first_master_ip` приходят из `ansible/group_vars/all/zz_generated.yml`, который генерирует `infra/generate_inventory.sh` из `terraform output` (источник истины — `infra/configurations/prod.tfvars`). В `base.yml` и `defaults/` — только плейсхолдеры.

## Секреты

**Живых учёток в репозитории нет по конструкции.**

- Зашифрованные vault-переменные (`databases`, `gitops`, `k8up`, `minio`, `monitoring`, `rabbitmq`, `registry`, `security`) — только локально. Здесь лежат `*.yml.example`-заглушки с именами ключей и `CHANGE_ME`.
- Чтобы развернуть: создай из примера реальный файл, `ansible-vault encrypt`, передай `--vault-password-file`.
- `vars/enduser.yml` **генерируется из `enduser.yml.j2`** на каждом прогоне — править нужно шаблон.
- `vault-credentials.txt` (unseal key + root token) — хранится только локально, в дереве отсутствует. Если появился — не коммить и считай скомпрометированным.

## Связка с infra

- `kubeconfig_path` / `first_master_ip` приходят из сгенерированного файла — дублировать их вручную не нужно.
- Прикладные ключи (`domain`, `storage_class`, enable-флаги) живут здесь, инфраструктурные — в `infra/`.
