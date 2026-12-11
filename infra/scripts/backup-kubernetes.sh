#!/bin/bash
# =============================================================================
# backup-kubernetes.sh — Pull /etc/kubernetes/ backups from all master nodes
#
# Connects to each master via SSH, creates a tarball of /etc/kubernetes/
# (PKI certs, admin.conf, kubelet config, static manifests), and copies it
# back to the local backup directory.
#
# Usage:
#   ./scripts/backup-kubernetes.sh                    # uses local SSH key
#   ./scripts/backup-kubernetes.sh /path/to/ssh_key   # custom SSH key
#
# Restore:
#   ./scripts/restore-kubernetes.sh <backup_dir> <master_ip>
# =============================================================================
set -euo pipefail

# --- Config ---
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Source cluster config to get SSH key, user, and master IPs
source "$SCRIPT_DIR/config.sh"

# Backup destination (local)
BACKUP_BASE="$REPO_DIR/backups/kubernetes"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_DIR="$BACKUP_BASE/$TIMESTAMP"

# Remote backup temp dir
REMOTE_TMP="/tmp/kubernetes-backup"

# Master IPs
IP_PREFIX="${ip_address_start:-10.0.0}"
MASTER_START="${master_node_ip_start:-122}"
MASTER_COUNT="${k8s_master_nodes:-3}"

# Parse masters
MASTERS=()
for i in $(seq 0 $((MASTER_COUNT - 1))); do
  ip="${IP_PREFIX}.$((MASTER_START + i))"
  MASTERS+=("$ip")
done

# --- Functions ---
log() { echo "[$(date +%H:%M:%S)] $*"; }
err() { echo "[ERROR] $*" >&2; }

cleanup() {
  log "Cleaning up local temp dir..."
  rm -rf "$BACKUP_DIR/.tmp" 2>/dev/null || true
}
trap cleanup EXIT

# --- Main ---
mkdir -p "$BACKUP_DIR"
echo "========================================================================"
echo "  Kubernetes Master Backup"
echo "  Date: $(date)"
echo "  Destination: $BACKUP_DIR"
echo "  Masters: ${MASTERS[*]}"
echo "========================================================================"

OVERALL_SUCCESS=true

for master_ip in "${MASTERS[@]}"; do
  echo ""
  log "=== Backing up master: $master_ip ==="

  # 1) Create a tarball of /etc/kubernetes/ on the remote master
  log "Creating tarball on $master_ip..."
  if ! ssh $SSH_OPTS "${VM_USER}@${master_ip}" \
    "sudo mkdir -p $REMOTE_TMP && \
     sudo tar czf \"$REMOTE_TMP/kubernetes-etc.tar.gz\" \
       --exclude='manifests/*.broken' \
       -C / etc/kubernetes && \
     sudo chown ${VM_USER}:${VM_USER} \"$REMOTE_TMP/kubernetes-etc.tar.gz\""; then
    err "Failed to create tarball on $master_ip"
    OVERALL_SUCCESS=false
    continue
  fi

  # 2) Copy the tarball back locally
  log "Downloading backup from $master_ip..."
  local_file="$BACKUP_DIR/${master_ip}_kubernetes-etc.tar.gz"
  if ! scp $SSH_OPTS "${VM_USER}@${master_ip}:$REMOTE_TMP/kubernetes-etc.tar.gz" \
    "$local_file"; then
    err "Failed to download backup from $master_ip"
    OVERALL_SUCCESS=false
    continue
  fi

  # 3) Also grab a snapshot of running pod state for reference
  log "Saving pod state snapshot from $master_ip..."
  ssh $SSH_OPTS "${VM_USER}@${master_ip}" \
    "kubectl get pods --all-namespaces -o wide" \
    > "$BACKUP_DIR/${master_ip}_pods.txt" 2>/dev/null || true
  ssh $SSH_OPTS "${VM_USER}@${master_ip}" \
    "kubectl get nodes -o wide" \
    > "$BACKUP_DIR/${master_ip}_nodes.txt" 2>/dev/null || true

  # 4) Clean up remote temp
  log "Cleaning up remote temp on $master_ip..."
  ssh $SSH_OPTS "${VM_USER}@${master_ip}" \
    "rm -rf $REMOTE_TMP" 2>/dev/null || true

  # 5) Verify local backup
    if [ -f "$local_file" ]; then
    size=$(du -h "$local_file" | cut -f1)
    log "✅ Backup saved: $local_file ($size)"
  else
    err "❌ Backup file missing after transfer from $master_ip"
    OVERALL_SUCCESS=false
  fi
done

# --- Summary ---
echo ""
echo "========================================================================"
if [ "$OVERALL_SUCCESS" = true ]; then
  log "✅ All master backups completed successfully"
else
  log "⚠️  Some backups had errors — check output above"
fi
log "Backup directory: $BACKUP_DIR"
log "Contents:"
ls -lh "$BACKUP_DIR"
echo "========================================================================"

# Print handy restore command
first_tarball=$(ls "$BACKUP_DIR"/*kubernetes-etc.tar.gz 2>/dev/null | head -1)
if [ -n "$first_tarball" ]; then
  first_ip="${MASTERS[0]}"
  echo ""
  echo "To restore a master, run:"
  echo "  ./scripts/restore-kubernetes.sh $BACKUP_DIR $first_ip"
fi
