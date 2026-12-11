#!/bin/bash
# host-prep.sh — подготовка Proxmox-хоста pve-node (10.0.0.100)
# Запуск (с рабочей станции):
#   ssh 10.0.0.100 'sudo bash -s' < scripts/pve-host-prep.sh
# или скопировать на хост и выполнить: sudo bash pve-host-prep.sh
#
# Что делает:
#   1. Диагностика удалённых-но-открытых файлов (кандидаты на освобождение места)
#   2. Включает KSM (дедупликация памяти гостей) — сейчас выключен, ksm.shared=0
#   3. Создаёт каталог /home/pve-disks под будущий datastore для диска 4-го воркера
#
# Ничего не удаляет и не перезагружает. Обратимо: systemctl disable --now ksmtuned

set -euo pipefail

echo "=== 1. Удалённые-но-открытые файлы >1 GiB (если есть — место вернётся после рестарта держателя) ==="
lsof +L1 2>/dev/null | awk 'NR==1 || $7+0 > 1073741824' | head -20 || true
echo

echo "=== 2. KSM ==="
if ! dpkg -s ksmtuned >/dev/null 2>&1; then
  echo "Устанавливаю ksmtuned..."
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y ksmtuned
fi

# Дефолт Debian слишком пассивный: срабатывает только при сильном давлении.
touch /etc/ksmtuned.conf
grep -q '^KSM_SLEEP_MSEC='   /etc/ksmtuned.conf || echo 'KSM_SLEEP_MSEC=20'    >> /etc/ksmtuned.conf
grep -q '^KSM_NPAGES_BOOST=' /etc/ksmtuned.conf || echo 'KSM_NPAGES_BOOST=300' >> /etc/ksmtuned.conf
grep -q '^KSM_NPAGES_MIN='   /etc/ksmtuned.conf || echo 'KSM_NPAGES_MIN=64'    >> /etc/ksmtuned.conf
grep -q '^KSM_NPAGES_MAX='   /etc/ksmtuned.conf || echo 'KSM_NPAGES_MAX=1250'  >> /etc/ksmtuned.conf

systemctl enable --now ksmtuned
systemctl restart ksmtuned
echo 1 > /sys/kernel/mm/ksm/run
echo "ksm/run=$(cat /sys/kernel/mm/ksm/run)"
echo

echo "=== 3. Каталог под datastore (175 GB свободно на /home) ==="
mkdir -p /home/pve-disks
chmod 755 /home/pve-disks
ls -ld /home/pve-disks
echo

echo "=== 4. Итог ==="
free -h
echo
df -h /var /home
echo
echo "KSM pages_shared: $(cat /sys/kernel/mm/ksm/pages_shared 2>/dev/null) страниц"
echo
echo "KSM даёт эффект не мгновенно — через 10-15 минут проверьте:"
echo "  watch -n5 'cat /sys/kernel/mm/ksm/pages_sharing /sys/kernel/mm/ksm/pages_shared; free -h'"
