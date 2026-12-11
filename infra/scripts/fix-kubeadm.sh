#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "$SCRIPT_DIR/config.sh" ] && source "$SCRIPT_DIR/config.sh"

if [ -z "$SSH_KEY" ]; then
  echo "ERROR: SSH key not found"
  exit 1
fi

# Get IPs from terraform output if config.sh didn't find them
if [ -z "$FIRST_MASTER" ]; then
  FIRST_MASTER=$(terraform output -json k8s_master_ips 2>/dev/null | jq -r '.[0]')
fi
ALL_MASTER_IPS="${ALL_MASTER_IPS:-$(terraform output -json k8s_master_ips 2>/dev/null | jq -r '.[]')}"
ALL_WORKER_IPS="${ALL_WORKER_IPS:-$(terraform output -json k8s_worker_ips 2>/dev/null | jq -r '.[]')}"

echo "=== Installing kubeadm via APT ==="

for ip in $ALL_MASTER_IPS $ALL_WORKER_IPS; do
  echo "Fixing $ip..."
  ssh -i $SSH_KEY -o StrictHostKeyChecking=no ${VM_USER}@$ip << 'ENDSSH'
    sudo rm -f /usr/local/bin/kubeadm /usr/local/bin/kubectl /usr/local/bin/kubelet
    sudo mkdir -p /etc/apt/keyrings
    sudo curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.29/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
    echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.29/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list
    sudo apt-get update -y
    sudo apt-get install -y kubeadm=1.29.0-1.1 kubectl=1.29.0-1.1 kubelet=1.29.0-1.1
    sudo systemctl enable kubelet
    /usr/bin/kubeadm version
ENDSSH
done

echo "=== Initializing cluster ==="
ssh -i $SSH_KEY -o StrictHostKeyChecking=no ${VM_USER}@$FIRST_MASTER << 'ENDSSH'
  sudo kubeadm reset --force 2>/dev/null || true
  sudo rm -rf /etc/kubernetes/ /var/lib/etcd /var/lib/kubelet/pki
  sudo kubeadm init --control-plane-endpoint=10.0.0.200:6443 --pod-network-cidr=10.244.0.0/16 --upload-certs
  sudo mkdir -p /home/ubuntu/.kube
  sudo cp /etc/kubernetes/admin.conf /home/ubuntu/.kube/config
  sudo chown ubuntu:ubuntu /home/ubuntu/.kube/config
ENDSSH

echo "=== Getting join commands ==="
CERT_KEY=$(ssh -i $SSH_KEY ${VM_USER}@$FIRST_MASTER "sudo kubeadm init phase upload-certs --upload-certs 2>/dev/null | tail -1")
JOIN_CMD=$(ssh -i $SSH_KEY ${VM_USER}@$FIRST_MASTER "sudo kubeadm token create --print-join-command")

for ip in $ALL_MASTER_IPS; do
  [ "$ip" = "$FIRST_MASTER" ] && continue
  echo "Joining master: $ip"
  ssh -i $SSH_KEY -o StrictHostKeyChecking=no ${VM_USER}@$ip "sudo kubeadm reset --force 2>/dev/null; sudo rm -rf /etc/kubernetes/; sudo systemctl restart containerd; sleep 5; sudo $JOIN_CMD --control-plane --certificate-key $CERT_KEY"
done

for ip in $ALL_WORKER_IPS; do
  echo "Joining worker: $ip"
  ssh -i $SSH_KEY -o StrictHostKeyChecking=no ${VM_USER}@$ip "sudo $JOIN_CMD"
done

echo "=== Installing CNI ==="
ssh -i $SSH_KEY ${VM_USER}@$FIRST_MASTER << 'ENDSSH'
  kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/master/manifests/calico.yaml
  kubectl apply -f https://raw.githubusercontent.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
  kubectl -n kube-system patch deployment metrics-server --type=json -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
ENDSSH

echo "=== Done ==="
ssh -i $SSH_KEY ${VM_USER}@$FIRST_MASTER "kubectl get nodes -o wide"
