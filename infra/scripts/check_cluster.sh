#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "$SCRIPT_DIR/config.sh" ] && source "$SCRIPT_DIR/config.sh"

if [ -z "$FIRST_MASTER" ] || [ -z "$SSH_KEY" ]; then
  echo "ERROR: Cannot determine master IP or SSH key"
  exit 1
fi

echo "=== Cluster Nodes ==="
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no ${VM_USER}@"$FIRST_MASTER" "kubectl get nodes -o wide"

echo -e "\n=== Cluster Pods (kube-system) ==="
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no ${VM_USER}@"$FIRST_MASTER" "kubectl get pods -n kube-system"

echo -e "\n=== MetalLB Services ==="
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no ${VM_USER}@"$FIRST_MASTER" "kubectl get ipaddresspools -n metallb-system 2>/dev/null || echo 'MetalLB not ready'"
