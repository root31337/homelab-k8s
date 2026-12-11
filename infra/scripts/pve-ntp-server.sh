#!/usr/bin/env bash
# =============================================================================
# LAN NTP server on the Proxmox VE host
#
# The cluster nodes default to ntp.ubuntu.com, which is unreachable from this
# network (UDP/123 times out), and there is no other NTP source in the LAN.
# PVE already ships chrony and is always powered on, so it becomes the time
# source for 10.0.0.0/24:
#
#   allow 10.0.0.0/24   -> answer NTP queries from the LAN
#   local stratum 10        -> keep answering even when the host itself has no
#                              upstream; nodes then stay consistent WITH EACH
#                              OTHER, which is what etcd and TLS need
#
# Run as root on 10.0.0.100:
#   scp scripts/pve-ntp-server.sh user@10.0.0.100:/tmp/
#   ssh -t user@10.0.0.100 'sudo bash /tmp/pve-ntp-server.sh'
#
# Idempotent: re-running never duplicates directives.
# =============================================================================
set -euo pipefail

LAN_NET="${LAN_NET:-10.0.0.0/24}"
CONF=/etc/chrony/chrony.conf

if [[ ${EUID} -ne 0 ]]; then
  echo "FATAL: must run as root" >&2
  exit 1
fi

if ! command -v chronyd >/dev/null 2>&1; then
  echo "FATAL: chrony is not installed. Install it first: apt-get install -y chrony" >&2
  exit 1
fi

if [[ ! -f ${CONF} ]]; then
  echo "FATAL: ${CONF} not found (unexpected chrony layout)" >&2
  exit 1
fi

backup="${CONF}.bak.$(date +%Y%m%d%H%M%S)"
cp -a "${CONF}" "${backup}"
echo "backup: ${backup}"

changed=0
if ! grep -Eq "^allow[[:space:]]+${LAN_NET}([[:space:]]|$)" "${CONF}"; then
  printf '\n# LAN NTP for the Kubernetes nodes (added by pve-ntp-server.sh)\nallow %s\n' "${LAN_NET}" >>"${CONF}"
  changed=1
fi

if ! grep -Eq '^local[[:space:]]+stratum[[:space:]]+10' "${CONF}"; then
  printf 'local stratum 10\n' >>"${CONF}"
  changed=1
fi

if [[ ${changed} -eq 0 ]]; then
  echo "config already correct, restarting chrony anyway"
fi

systemctl enable chrony >/dev/null 2>&1 || true
systemctl restart chrony
sleep 2

echo
echo "=== listener ==="
ss -lunp | grep -E ':123\b' || echo "WARNING: chrony is not listening on UDP/123"

echo
echo "=== tracking (stratum 10 / Leap normal means the host itself has a source) ==="
chronyc tracking || true

echo
echo "=== sources ==="
chronyc sources -v 2>/dev/null | sed -n '1,12p' || true

echo
if command -v pve-firewall >/dev/null 2>&1; then
  echo "=== pve-firewall ==="
  pve-firewall status 2>/dev/null | sed -n '1,6p' || true
  if pve-firewall status 2>/dev/null | grep -qi 'status: enabled'; then
    cat <<'EOF'
NOTE: the PVE firewall is enabled. If the nodes still time out on UDP/123,
allow it: Datacenter -> Firewall -> Add (direction in, protocol udp,
dest port 123, action ACCEPT) or add to /etc/pve/firewall/cluster.fw.
EOF
  fi
fi

echo
echo "Done. Verify from a cluster node:"
echo "  timedatectl show -p NTPSynchronized --value   # -> yes"
