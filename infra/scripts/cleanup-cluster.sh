#!/bin/bash
set -euo pipefail

# ── Full cluster application wipe ───────────────────────
# Destroys all Helm releases and application namespaces,
# leaving the Kubernetes cluster and VMs intact.
# Unlike install.sh --cleanup, this does NOT use status tracking
# — it brute-force removes everything it knows about.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Load config
CONFIG_SCRIPT="$REPO_DIR/scripts/config.sh"
if [ -f "$CONFIG_SCRIPT" ]; then
  source "$CONFIG_SCRIPT"
fi

echo "══════════════════════════════════════════════════"
echo " FULL CLUSTER APPLICATION WIPE"
echo " This will remove ALL applications, secrets, and"
echo " namespaces from the Kubernetes cluster."
echo " The cluster itself (VMs, kubeadm) stays intact."
echo "══════════════════════════════════════════════════"
echo ""

read -r -p "Are you SURE? Type 'yes' to confirm: " reply
if [ "$reply" != "yes" ]; then
  echo "Aborted."
  exit 0
fi

echo ""
echo "=== Phase 1: Remove all Helm releases ==="
RELEASES=$(helm list -A -q 2>/dev/null)
for rel in $RELEASES; do
  local ns=$(helm list -A -f "^${rel}$" -o json 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin)[0].get('namespace',''))" 2>/dev/null || echo "")
  echo "  Uninstalling $rel (ns: $ns)..."
  helm uninstall "$rel" -n "$ns" 2>/dev/null || true
done

echo ""
echo "=== Phase 2: Remove application namespaces ==="
NAMESPACES=(
  grafana loki monitoring minio gitlab jenkins karma opensearch
  semaphore n8n keycloak vault sealed-secrets docker-registry
  nextcloud databases gitlab-runner nexus patroni argocd argo-workflows
  awx kubernetes-dashboard docuwiki home-assistant jitsi headlamp
  cert-manager kafka matrix harbor openvas
)
for ns in "${NAMESPACES[@]}"; do
  echo "  Deleting namespace $ns..."
  kubectl delete namespace "$ns" --ignore-not-found --wait=false 2>/dev/null || true
done

echo ""
echo "=== Phase 3: Remove stuck PVs/PVCs pointing to dead nodes ==="
kubectl get pv --no-headers 2>/dev/null | grep -E 'Lost|Failed|Released' | awk '{print $1}' | while read pv; do
  echo "  Patching+deleting stuck PV $pv..."
  kubectl patch pv "$pv" -p '{"metadata":{"finalizers":null}}' --type=merge 2>/dev/null || true
  kubectl delete pv "$pv" --ignore-not-found 2>/dev/null || true
done

kubectl get pvc -A --no-headers 2>/dev/null | grep -E 'Lost|Failed|Pending' | awk '{print $1, $2}' | while read ns pvc; do
  echo "  Deleting stuck PVC $pvc in $ns..."
  kubectl delete pvc "$pvc" -n "$ns" --ignore-not-found 2>/dev/null || true
done

echo ""
echo "=== Phase 4: Clean install status ==="
rm -f /tmp/install-status/*.installed 2>/dev/null || true

echo ""
echo "══════════════════════════════════════════════════"
echo " Cluster applications wiped clean."
echo " Ready for: ansible-playbook ansible/playbooks/k8s_apps.yml"
echo "══════════════════════════════════════════════════"
