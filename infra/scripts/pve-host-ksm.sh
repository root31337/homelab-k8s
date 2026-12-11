#!/bin/bash
# pve-host-ksm.sh — включает KSM (Kernel Samepage Merging) на Proxmox-хосте pve-node
#
# Запуск (с рабочей станции):
#   ssh 10.0.0.100 'sudo bash -s' < scripts/pve-host-ksm.sh
# Проверить эффект:
#   ssh 10.0.0.100 'sudo bash -s -- --status' < scripts/pve-host-ksm.sh
#
# Зачем: на хосте 123 из 125 GiB занято, в свопе 17 GiB. Много VM гоняют одни и
# те же страницы (ядро, glibc, нулевые страницы) — KSM склеивает идентичные
# страницы в одну, освобождая память. Ничего не удаляет и не перезагружает.
#
# Обратимо: systemctl disable --now ksmtuned   (или ksm.service)
#           echo 0 > /sys/kernel/mm/ksm/run
#
# Параметры подобраны мягче дефолтных (KSM_SLEEP_MSEC=50 вместо 20): хост уже
# под нагрузкой ~10, агрессивное сканирование добавило бы CPU. Если захочется
# быстрее — уменьшить KSM_SLEEP_MSEC в /etc/ksmtuned.conf и перезапустить.

set -euo pipefail

KSM=/sys/kernel/mm/ksm

status() {
  echo "=== KSM: статус ==="
  for f in run pages_shared pages_sharing pages_unshared pages_volatile \
           pages_to_scan sleep_millisecs full_scans merge_across_nodes; do
    [ -r "$KSM/$f" ] && printf '  %-20s %s\n' "$f" "$(cat "$KSM/$f")"
  done
  echo
  # 4096 байт на страницу
  local shared sharing
  shared=$(cat "$KSM/pages_shared" 2>/dev/null || echo 0)
  sharing=$(cat "$KSM/pages_sharing" 2>/dev/null || echo 0)
  echo "  разделяемых страниц:   $sharing ($(( sharing * 4096 / 1024 / 1024 )) MiB участвует)"
  echo "  склеено (экономия):    $(( sharing > shared ? (sharing - shared) * 4096 / 1024 / 1024 : 0 )) MiB"
  echo
  free -h
  echo
  echo "  Служба: $(systemctl is-active ksmtuned 2>/dev/null || systemctl is-active ksm.service 2>/dev/null || echo 'нет')"
}

if [ "${1:-}" = "--status" ]; then
  status
  exit 0
fi

if [ ! -d "$KSM" ]; then
  echo "ОШИБКА: ядро $KSM не поддерживает KSM" >&2
  exit 1
fi

if [ "$(id -u)" -ne 0 ]; then
  echo "ОШИБКА: нужен root (запускать через sudo)" >&2
  exit 1
fi

echo "=== 1. ksmtuned (динамическое управление: сканирует при нехватке памяти, спит при избытке) ==="
MODE=""
if dpkg -s ksmtuned >/dev/null 2>&1 || {
     echo "  пакета нет, пробую установить..."
     apt-get update -qq >/dev/null 2>&1 || true
     DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ksmtuned >/dev/null 2>&1
   }; then
  CFG=/etc/ksmtuned.conf
  touch "$CFG"
  kv() { grep -q "^$1=" "$CFG" || echo "$1=$2" >> "$CFG"; }
  kv KSM_SLEEP_MSEC   50
  kv KSM_NPAGES_BOOST 300
  kv KSM_NPAGES_DECAY 50
  kv KSM_NPAGES_MIN   128
  kv KSM_NPAGES_MAX   2000
  kv KSM_THRES_COEF   20
  systemctl enable ksmtuned >/dev/null 2>&1
  systemctl restart ksmtuned
  MODE="ksmtuned"
  echo "  ok: ksmtuned активен, конфиг $CFG"
else
  echo "  пакет недоступен — ставлю статический systemd-юнит"
  cat >/etc/systemd/system/ksm.service <<'EOF'
[Unit]
Description=Enable Kernel Samepage Merging
After=multi-user.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'echo 2000 > /sys/kernel/mm/ksm/pages_to_scan; echo 50 > /sys/kernel/mm/ksm/sleep_millisecs; echo 1 > /sys/kernel/mm/ksm/run'
ExecStop=/bin/sh -c 'echo 0 > /sys/kernel/mm/ksm/run'

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now ksm.service >/dev/null 2>&1
  MODE="ksm.service"
  echo "  ok: ksm.service активен"
fi

# ksmtuned включает KSM не сразу и не всегда (зависит от свободной памяти).
# На этом хосте свободной памяти ~1 GiB, так что включаем сразу.
if [ "$(cat "$KSM/run")" != "1" ]; then
  echo 1 >"$KSM/run"
  echo "  run был 0 — включил принудительно (свободной памяти почти нет)"
fi

echo
echo "=== 2. Результат ==="
status

echo
echo "Склеивание идёт постепенно: первые страницы через 1–2 минуты,"
echo "основной эффект — через 10–20 минут. Проверить ещё раз:"
echo "  ssh 10.0.0.100 'sudo bash -s -- --status' < scripts/pve-host-ksm.sh"
echo
echo "Отключить:  systemctl disable --now $MODE && echo 0 > $KSM/run"
