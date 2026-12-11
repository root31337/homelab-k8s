#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "$SCRIPT_DIR/config.sh" ] && source "$SCRIPT_DIR/config.sh"

if [ -z "$FIRST_MASTER" ] || [ -z "$SSH_KEY" ]; then
  echo "ERROR: Cannot determine master IP or SSH key"
  exit 1
fi

echo "Checking and fixing NotReady nodes..."

NOT_READY=$(ssh -i "$SSH_KEY" ${VM_USER}@"$FIRST_MASTER" "kubectl get nodes --no-headers | grep NotReady | awk '{print \$1}'" 2>/dev/null)

for node in $NOT_READY; do
  echo "Fixing node: $node"
  NODE_IP=$(ssh -i "$SSH_KEY" ${VM_USER}@"$FIRST_MASTER" "kubectl get node $node -o jsonpath='{.status.addresses[?(@.type==\"InternalIP\")].address}'")
  echo "Restarting kubelet on $node ($NODE_IP)..."
  ssh -i "$SSH_KEY" ${VM_USER}@"$NODE_IP" "sudo systemctl restart containerd && sudo systemctl restart kubelet"
  sleep 10
done

echo "Nodes status:"
ssh -i "$SSH_KEY" ${VM_USER}@"$FIRST_MASTER" "kubectl get nodes -o wide"
