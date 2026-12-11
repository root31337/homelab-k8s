#!/bin/bash
# =============================================================================
# restore-kubernetes.sh — Restore /etc/kubernetes/ on a master node from backup
#
# Usage:
#   ./scripts/restore-kubernetes.sh <backup_dir> <master_ip>
#
# Example:
#   ./scripts/restore-kubernetes.sh backups/kubernetes/20250625_120000 10.0.0.122
#
# ⚠️ DANGER: This replaces the live /etc/kubernetes/ on the target master.
#   - The target will need kubelet restart and may temporarily lose connectivity
#   - Do NOT run on more than one master at a time (quorum loss risk)
#   - A backup of the current (live) state is always created first
# =============================================================================
set -euo pipefail

if [ $# -lt 2 ]; then
  echo "Usage: $0 <backup_dir> <master_ip>"
  echo ""
  echo "Example: $0 backups/kubernetes/20250625_120000 10.0.0.122"
  echo ""
  echo "Available backups:"
  ls -d "$(cd "$(dirname "$0")/.." && pwd)/backups/kubernetes"/*/ 2>/dev/null || echo "  (none found)"
  exit 1
fi

BACKUP_DIR="$1"
MASTER_IP="$2"

# --- Setup ---
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/config.sh"

BACKUP_FILE="$BACKUP_DIR/${MASTER_IP}_kubernetes-etc.tar.gz"

# --- Validation ---
if [ ! -f "$BACKUP_FILE" ]; then
  echo "ERROR: Backup file not found: $BACKUP_FILE"
  echo ""
  echo "Available backup files in $BACKUP_DIR:"
  ls -lh "$BACKUP_DIR"/*kubernetes-etc.tar.gz 2>/dev/null || echo "  (none)"
  exit 1
fi

BACKUP_SIZE=$(du -h "$BACKUP_FILE" | cut -f1)
BACKUP_DATE=$(date -r "$BACKUP_FILE" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "unknown")
TMP_RESTORE="/tmp/kubernetes-restore"

echo "========================================================================"
echo "  ⚠️  KUBERNETES MASTER RESTORE"
echo ""
echo "  Target:   $MASTER_IP"
echo "  Backup:   $BACKUP_FILE ($BACKUP_SIZE)"
echo "  Date:     $BACKUP_DATE"
echo ""
echo "  ⚠️  This will REPLACE /etc/kubernetes/ on $MASTER_IP"
echo "     A safety backup of the current state will be created first."
echo "========================================================================"
echo ""
read -r -p "Are you sure you want to proceed? (type 'yes' to confirm): " CONFIRM
if [ "$CONFIRM" != "yes" ]; then
  echo "Aborted."
  exit 1
fi

# --- Safety: backup current state first ---
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
SAFETY_BACKUP="$BACKUP_DIR/${MASTER_IP}_PRE_RESTORE_${TIMESTAMP}.tar.gz"
echo ""
echo "🛡️  Creating safety backup of current state..."
ssh $SSH_OPTS "${VM_USER}@${MASTER_IP}" \
  "sudo tar czf /tmp/kubernetes-pre-restore.tar.gz -C / etc/kubernetes && \
   sudo chown ${VM_USER}:${VM_USER} /tmp/kubernetes-pre-restore.tar.gz" || {
  echo "ERROR: Failed to create safety backup — aborting."
  exit 1
}
scp $SSH_OPTS "${VM_USER}@${MASTER_IP}:/tmp/kubernetes-pre-restore.tar.gz" "$SAFETY_BACKUP"
ssh $SSH_OPTS "${VM_USER}@${MASTER_IP}" "rm -f /tmp/kubernetes-pre-restore.tar.gz"
echo "✅ Safety backup saved: $SAFETY_BACKUP"

# --- Copy restore tarball to master ---
echo ""
echo "📤 Uploading backup to $MASTER_IP..."
scp $SSH_OPTS "$BACKUP_FILE" "${VM_USER}@${MASTER_IP}:$TMP_RESTORE/kubernetes-etc.tar.gz"

# --- Extract and apply ---
echo "🔧 Extracting and applying backup..."
ssh $SSH_OPTS "${VM_USER}@${MASTER_IP}" \
  "set -e
   echo '=== Stopping kubelet to prevent conflicts ==='
   sudo systemctl stop kubelet || true

   echo '=== Creating backup of existing /etc/kubernetes/ ==='
   sudo mv /etc/kubernetes /etc/kubernetes.old.\$(date +%s) || true

   echo '=== Extracting backup ==='
   sudo mkdir -p /etc/kubernetes
   sudo tar xzf \"$TMP_RESTORE/kubernetes-etc.tar.gz\" -C /

   echo '=== Setting correct permissions ==='
   sudo chmod 600 /etc/kubernetes/*.conf 2>/dev/null || true
   sudo chmod 644 /etc/kubernetes/pki/*.crt 2>/dev/null || true
   sudo chmod 600 /etc/kubernetes/pki/*.key 2>/dev/null || true
   sudo chown -R root:root /etc/kubernetes/

   echo '=== Starting kubelet ==='
   sudo systemctl daemon-reload
   sudo systemctl start kubelet

   echo '=== Cleaning up ==='
   rm -rf $TMP_RESTORE" || {
  echo "ERROR: Restore failed on $MASTER_IP"
  echo "Safety backup available at: $SAFETY_BACKUP"
  exit 1
}

echo ""
echo "========================================================================"
echo "✅ Restore completed on $MASTER_IP"
echo ""
echo "   The kubelet has been restarted. Verify the node status:"
echo "     ssh ${VM_USER}@${MASTER_IP} 'kubectl get nodes'"
echo ""
echo "   If something went wrong, restore from safety backup:"
echo "     ${SAFETY_BACKUP}"
echo "========================================================================"
