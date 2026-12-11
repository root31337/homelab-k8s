#!/bin/bash

# ====================================================
# setup-cluster.sh — bootstrap HA k8s cluster
# All config values must be passed as environment variables:
#   MASTER_IPS, WORKER_IPS, STORAGE_IPS, LB_IP
#   POD_NETWORK, METALLB_RANGE, K8S_VERSION, VM_USER
#   CILIUM_VERSION, METALLB_VERSION, CERT_EMAIL
#   CLOUDFLARE_API_TOKEN
#   LONGHORN_VERSION, TRAEFIK_VERSION
# ====================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Source shared config (reads tfvars, detects SSH key/user/IPs)
CONFIG_SCRIPT="$SCRIPT_DIR/config.sh"
[ -f "$CONFIG_SCRIPT" ] && source "$CONFIG_SCRIPT"

# All config values must be passed as environment variables by Terraform null_resource.
# No hardcoded defaults — versions and user config come from variables.tf / prod.tfvars.
POD_NETWORK="${POD_NETWORK:-10.244.0.0/16}"

echo "========================================="
echo "Setting up Kubernetes cluster"
echo "MASTER_IPS=$MASTER_IPS"
echo "WORKER_IPS=$WORKER_IPS"
echo "STORAGE_IPS=$STORAGE_IPS"
echo "LB_IP=$LB_IP"
echo "K8S_VERSION=$K8S_VERSION"
echo "CILIUM_VERSION=$CILIUM_VERSION"
echo "========================================="

# --- validation ---
if [ -z "$MASTER_IPS" ] || [ -z "$WORKER_IPS" ] || [ -z "$LB_IP" ]; then
  echo "ERROR: MASTER_IPS, WORKER_IPS, and LB_IP env vars are required"
  exit 1
fi

FIRST_MASTER=$(echo "$MASTER_IPS" | awk '{print $1}')
ALL_NODE_IPS="$MASTER_IPS $WORKER_IPS $STORAGE_IPS"

# --- SSH setup (config.sh already set SSH_KEY/SSH_OPTS/VM_USER) ---
if [ ! -f "$SSH_KEY" ]; then
  echo "ERROR: SSH key not found at $SSH_KEY"
  exit 1
fi

run_ssh() {
  local ip=$1; shift
  ssh $SSH_OPTS ${VM_USER}@"$ip" "$@"
}

run_sudo() {
  local ip=$1
  local cmd="$2"
  ssh $SSH_OPTS ${VM_USER}@"$ip" "sudo bash -c '$(echo "$cmd" | sed "s/'/'\\\\''/g")'"
}

wait_apt() {
  local ip=$1
  local max=60 count=0
  while run_ssh "$ip" "sudo lsof /var/lib/dpkg/lock-frontend 2>/dev/null" >/dev/null 2>&1; do
    count=$((count+1))
    [ $count -ge $max ] && break
    sleep 5
  done
}

put_script() {
  # scp a local file content as a script to remote, then execute it with sudo
  local ip=$1
  local content="$2"
  local remote_path="/tmp/setup-script-${RANDOM}.sh"
  echo "$content" | ssh $SSH_OPTS ${VM_USER}@"$ip" "cat > $remote_path && sudo bash $remote_path && rm -f $remote_path"
}

echo "========================================="
echo " 0. WAIT FOR CLOUD-INIT + SSH"
echo "========================================="
for ip in $LB_IP $ALL_NODE_IPS; do
  echo "Waiting for $ip..."
  ssh-keygen -R "$ip" 2>/dev/null
  for i in $(seq 1 90); do
    if run_ssh "$ip" "echo ready" 2>/dev/null; then
      echo "$ip SSH OK"
      break
    fi
    [ "$i" -eq 90 ] && { echo "ERROR: $ip unreachable after 15 min"; exit 1; }
    sleep 10
  done
  for i in $(seq 1 60); do
    if run_ssh "$ip" "sudo cloud-init status 2>/dev/null | grep -q done"; then
      echo "$ip cloud-init done"
      break
    fi
    [ "$i" -eq 60 ] && echo "WARN: $ip cloud-init not done, continuing..."
    sleep 10
  done
  wait_apt "$ip"
done

echo "========================================="
echo " 1. HAPROXY ON $LB_IP"
echo "========================================="
wait_apt "$LB_IP"
cat > /tmp/haproxy.cfg << 'HEOF'
global
    log /dev/log local0
    maxconn 2000
    user haproxy
    group haproxy

defaults
    log global
    mode tcp
    option tcplog
    timeout connect 5000
    timeout client 50000
    timeout server 50000

frontend k8s_api
    bind 0.0.0.0:6443
    default_backend k8s_masters

backend k8s_masters
    balance roundrobin
    option tcp-check
HEOF

IDX=1
for ip in $MASTER_IPS; do
  echo "    server master-${IDX} ${ip}:6443 check fall 3 rise 2" >> /tmp/haproxy.cfg
  IDX=$((IDX+1))
done

scp -i $SSH_KEY -o StrictHostKeyChecking=no /tmp/haproxy.cfg ${VM_USER}@"$LB_IP":/tmp/haproxy.cfg
run_sudo "$LB_IP" "rm -f /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock 2>/dev/null; dpkg --configure -a 2>/dev/null; apt-get update -y && apt-get install -y haproxy && cp /tmp/haproxy.cfg /etc/haproxy/haproxy.cfg && systemctl restart haproxy && systemctl enable haproxy 2>/dev/null && echo 'HAProxy ready'"
rm -f /tmp/haproxy.cfg

echo "========================================="
echo " 2. K8S VERSION RESOLVE"
echo "========================================="
K8S_PATCH_VERSION=""
for attempt in 1 2 3 4 5; do
  K8S_PATCH_VERSION=$(curl -fsSL --connect-timeout 10 "https://dl.k8s.io/release/stable-${K8S_VERSION}.txt" 2>/dev/null || echo "")
  [ -n "$K8S_PATCH_VERSION" ] && break
  sleep 5
done
K8S_PATCH_VERSION="${K8S_PATCH_VERSION:-v${K8S_VERSION}.15}"
echo "Using: $K8S_PATCH_VERSION"

echo "========================================="
echo " 3. BASE PACKAGES ON ALL NODES"
echo "========================================="
K8S_MINOR=$(echo "$K8S_VERSION" | sed 's/v//')

BASE_SCRIPT="#!/bin/bash
set -e
swapoff -a
sed -i '/ swap / s/^/#/' /etc/fstab
modprobe overlay 2>/dev/null || true
modprobe br_netfilter 2>/dev/null || true

cat > /etc/sysctl.d/kubernetes.conf << 'SYSEOF'
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward = 1
SYSEOF
sysctl --system 2>/dev/null || true

apt-get update -y 2>&1 | tail -1
apt-get install -y apt-transport-https ca-certificates curl gnupg conntrack socat nfs-common 2>&1 | tail -1

# containerd (skip if already installed)
if ! which containerd &>/dev/null; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg 2>/dev/null | gpg --dearmor -o /etc/apt/keyrings/docker.gpg 2>/dev/null
  echo \"deb [arch=\$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \$(lsb_release -cs) stable\" > /etc/apt/sources.list.d/docker.list
  apt-get update -y 2>&1 | tail -1
  apt-get install -y containerd.io 2>&1 | tail -1
fi

mkdir -p /etc/containerd
containerd config default > /etc/containerd/config.toml 2>/dev/null || true
if [ -f /etc/containerd/config.toml ]; then
  sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml 2>/dev/null
fi
# Add docker.io registry mirrors. production.cloudfront.docker.com (Docker
# Hub's blob CDN) is unreachable from this network, so every blob request to
# registry-1.docker.io hangs and image pulls fail with DeadlineExceeded.
# mirror.gcr.io serves the same content and is reachable, so it must come first.
cat >> /etc/containerd/config.toml << 'MIRROREOF'

[plugins.\"io.containerd.grpc.v1.cri\".registry.mirrors.\"docker.io\"]
  endpoint = [\"https://mirror.gcr.io\", \"https://dockerhub.timeweb.cloud\", \"https://registry-1.docker.io\"]
MIRROREOF
systemctl restart containerd 2>/dev/null
systemctl enable containerd 2>/dev/null

# k8s binaries
DL_BASE='https://dl.k8s.io/release/${K8S_PATCH_VERSION}/bin/linux/amd64'
for binary in kubeadm kubelet kubectl; do
  if ! which \$binary &>/dev/null; then
    curl -fsSL --connect-timeout 30 --retry 5 \"\${DL_BASE}/\${binary}\" -o /usr/local/bin/\${binary} 2>&1
    chmod 755 /usr/local/bin/\${binary}
  fi
done

# crictl
if ! which crictl &>/dev/null; then
  curl -fsSL --connect-timeout 30 --retry 5 'https://github.com/kubernetes-sigs/cri-tools/releases/download/${K8S_PATCH_VERSION}/crictl-${K8S_PATCH_VERSION}-linux-amd64.tar.gz' -o /tmp/crictl.tar.gz 2>/dev/null && tar -xzf /tmp/crictl.tar.gz -C /usr/local/bin/ 2>/dev/null && rm -f /tmp/crictl.tar.gz || true
fi
if ! which crictl &>/dev/null; then
  curl -fsSL --connect-timeout 30 --retry 5 'https://github.com/kubernetes-sigs/cri-tools/releases/download/v${K8S_MINOR}.0/crictl-v${K8S_MINOR}.0-linux-amd64.tar.gz' -o /tmp/crictl.tar.gz 2>/dev/null && tar -xzf /tmp/crictl.tar.gz -C /usr/local/bin/ 2>/dev/null && rm -f /tmp/crictl.tar.gz || true
fi
chmod 755 /usr/local/bin/crictl 2>/dev/null

# kubelet service (check both service + drop-in)
if [ ! -f /etc/systemd/system/kubelet.service ]; then
  cat > /etc/systemd/system/kubelet.service << 'KSEOF'
[Unit]
Description=kubelet: The Kubernetes Node Agent
Documentation=https://kubernetes.io/docs/home/
Wants=network-online.target
After=network-online.target

[Service]
ExecStart=/usr/local/bin/kubelet
Restart=always
StartLimitInterval=0
RestartSec=10

[Install]
WantedBy=multi-user.target
KSEOF
fi

mkdir -p /etc/systemd/system/kubelet.service.d
if [ ! -f /etc/systemd/system/kubelet.service.d/10-kubeadm.conf ]; then
  cat > /etc/systemd/system/kubelet.service.d/10-kubeadm.conf << 'KDEOF'
[Service]
Environment=\"KUBELET_KUBECONFIG_ARGS=--bootstrap-kubeconfig=/etc/kubernetes/bootstrap-kubelet.conf --kubeconfig=/etc/kubernetes/kubelet.conf\"
Environment=\"KUBELET_CONFIG_ARGS=--config=/var/lib/kubelet/config.yaml\"
ExecStartPre=/bin/bash -c \"if [ -f /var/lib/kubelet/cpu_manager_state ]; then rm -f /var/lib/kubelet/cpu_manager_state; fi\"
ExecStart=
ExecStart=/usr/local/bin/kubelet \$KUBELET_KUBECONFIG_ARGS \$KUBELET_CONFIG_ARGS \$KUBELET_EXTRA_ARGS
KDEOF
fi

systemctl daemon-reload 2>/dev/null
systemctl enable kubelet 2>/dev/null

# Resolve Harbor internal registry to its MetalLB LoadBalancer IP. The public
# record (203.0.113.10) is unreachable from inside the cluster, which made
# image pulls via harbor.example.com time out. Keep the IP in sync with
# the harbor ingress LoadBalancer address (currently 10.0.0.160).
grep -q 'harbor.example.com' /etc/hosts || echo '10.0.0.160 harbor.example.com' >> /etc/hosts

echo \"\$(hostname): base packages ready\"
"

echo "Installing base packages on all nodes in parallel..."
pids=""
for ip in $LB_IP $ALL_NODE_IPS; do
  ( wait_apt "$ip" && put_script "$ip" "$BASE_SCRIPT" && echo "$ip done" ) &
  pids="$pids $!"
done
echo "Waiting for all nodes to finish base packages..."
for pid in $pids; do
  wait "$pid" 2>/dev/null || echo "WARNING: a node installation had an issue"
done
echo "Base packages complete on all nodes"

echo "========================================="
echo " 3b. PRE-PULL SLOW IMAGES ON ALL NODES"
echo "========================================="
SLOW_IMAGES="\
quay.io/minio/minio:RELEASE.2024-11-17T00-48-27Z \
quay.io/keycloak/keycloak:26.6.2 \
docker.io/grafana/grafana:latest \
docker.io/grafana/loki:latest \
docker.io/opensearchproject/opensearch:latest \
docker.io/semaphoreui/semaphore:latest \
docker.io/jenkins/jenkins:latest"

PREPULL_SCRIPT="for img in ${SLOW_IMAGES}; do
  timeout 120 ctr -n k8s.io image pull \$img 2>&1 | tail -1 | grep -qi 'completed\|exists' && echo \"\$img ok\" || echo \"\$img failed (will retry during helm)\"
done"

pids=""
for ip in $ALL_NODE_IPS; do
  ( run_sudo "$ip" "$PREPULL_SCRIPT" && echo "Pre-pull ok on $ip" ) &
  pids="$pids $!"
done
for pid in $pids; do
  wait "$pid" 2>/dev/null || true
done
echo "Pre-pull complete"

echo "========================================="
echo " 3c. PRE-PULL K8S IMAGES ON ALL NODES"
echo "========================================="
K8S_IMAGE_SCRIPT="for i in 1 2 3; do
  kubeadm config images pull --kubernetes-version=${K8S_PATCH_VERSION} 2>&1 | tail -1 | grep -qi 'pulled' && break
  echo 'Retrying K8s image pull...' && sleep 15
done"
pids=""
for ip in $ALL_NODE_IPS; do
  ( run_sudo "$ip" "$K8S_IMAGE_SCRIPT" && echo "K8s images ok on $ip" ) &
  pids="$pids $!"
done
for pid in $pids; do
  wait "$pid" 2>/dev/null || true
done
echo "K8s image pre-pull complete"

echo "========================================="
echo " 4. INIT FIRST MASTER ($FIRST_MASTER)"
echo "========================================="

INIT_SCRIPT="#!/bin/bash
set -e

# cleanup for idempotency
kubeadm reset --force 2>/dev/null || true
rm -rf /etc/kubernetes/ /var/lib/etcd /var/lib/kubelet/* /home/${VM_USER}/.kube /root/.kube
rm -f /etc/cni/net.d/* 2>/dev/null || true

systemctl restart containerd
sleep 5

# kubeadm init with retry
for try in 1 2 3; do
  echo 'kubeadm init attempt \$try...'
  OUT=\$(kubeadm init --control-plane-endpoint=${LB_IP}:6443 --pod-network-cidr=${POD_NETWORK} --upload-certs 2>&1)
  if [ \$? -eq 0 ]; then
    echo 'SUCCESS'
    echo \"\$OUT\" > /tmp/kubeadm-init-output.txt
    break
  fi
  echo 'Attempt \$try failed, retrying in 15s...'
  echo \"\$OUT\" | tail -5
  sleep 15
done

if [ \"\$try\" -eq 3 ] && [ ! -f /etc/kubernetes/admin.conf ]; then
  echo 'FATAL: kubeadm init failed'
  journalctl -xeu kubelet --no-pager -n 50 || true
  exit 1
fi

mkdir -p /home/${VM_USER}/.kube /root/.kube
cp -i /etc/kubernetes/admin.conf /home/${VM_USER}/.kube/config 2>/dev/null || true
chown ${VM_USER}:${VM_USER} /home/${VM_USER}/.kube/config 2>/dev/null || true
cp -i /etc/kubernetes/admin.conf /root/.kube/config 2>/dev/null || true

# Fix RBAC: kubeadm 1.36 uses O=kubeadm:cluster-admins but default
# cluster-admin binding only has system:masters group
kubectl --kubeconfig=/etc/kubernetes/admin.conf create clusterrolebinding kubeadm-cluster-admins \
  --clusterrole=cluster-admin --group=kubeadm:cluster-admins 2>/dev/null || true

echo 'First master initialized'
"

put_script "$FIRST_MASTER" "$INIT_SCRIPT"

echo "========================================="
echo " 4b. RESET STALE APISERVERS ON OTHER MASTERS (fix LB round-robin TLS)"
echo "========================================="
# After a partial/previous cluster run, master-2/3 (.123/.124) may still run the
# OLD kube-apiserver (old CA). haproxy round-robins LB .200 across all masters,
# so ~2/3 of kubectl/cilium/join connections via the LB hit the stale apiserver
# and fail TLS verification (curl: 'unable to verify the first certificate'),
# which hangs the Cilium wait and breaks control-plane joins.
# Reset the stale masters NOW so their 6443 goes dark and haproxy tcp-check
# (fall 3) pulls them out of rotation; LB then serves only the healthy master-1.
for ip in $MASTER_IPS; do
  [ "$ip" = "$FIRST_MASTER" ] && continue
  echo "Resetting stale kube components on $ip ..."
  run_sudo "$ip" "
    systemctl stop kubelet 2>/dev/null || true
    kubeadm reset --force 2>/dev/null || true
    rm -rf /etc/kubernetes/ /var/lib/etcd /var/lib/kubelet/* /etc/cni/net.d/* /home/${VM_USER}/.kube
    systemctl restart containerd 2>/dev/null || true
    echo 'stale master $ip reset done'
  " 2>&1 | tail -1
done
echo "Waiting for haproxy to mark stale masters DOWN (tcp-check fall 3)..."
sleep 20

echo "========================================="
echo " 5. PRE-PULL CILIUM ON ALL NODES (parallel)"
echo "========================================="
CILIUM_VER=$(echo "$CILIUM_VERSION" | sed 's/^v//')
CILIUM_IMAGES="quay.io/cilium/cilium:${CILIUM_VER} quay.io/cilium/operator-generic:${CILIUM_VER} quay.io/cilium/cilium-envoy:v1.31.5"

PREPULL_SCRIPT="for img in ${CILIUM_IMAGES}; do
  for attempt in 1 2 3; do
    ctr image pull \$img 2>&1 | tail -1 | grep -qi 'completed\|exists' && break
    sleep 5
  done
done"

pids=""
for ip in $ALL_NODE_IPS; do
  ( run_sudo "$ip" "$PREPULL_SCRIPT" && echo "Cilium images ok on $ip" ) &
  pids="$pids $!"
done
for pid in $pids; do
  wait "$pid" 2>/dev/null || true
done

echo "========================================="
echo " 6. INSTALL CILIUM"
echo "========================================="
run_sudo "$FIRST_MASTER" "
export KUBECONFIG=/etc/kubernetes/admin.conf
if ! which cilium &>/dev/null; then
  curl -fsSL --retry 5 --connect-timeout 30 'https://github.com/cilium/cilium-cli/releases/latest/download/cilium-linux-amd64.tar.gz' -o /tmp/cilium.tar.gz
  tar -xzf /tmp/cilium.tar.gz -C /usr/local/bin/ 2>/dev/null
  rm -f /tmp/cilium.tar.gz
  chmod 755 /usr/local/bin/cilium
fi
cilium install --set cluster.name=k8s-cluster --set cluster.id=1 --set ipv6.enabled=false --version ${CILIUM_VERSION} 2>&1
"

echo "Waiting for Cilium..."
for i in $(seq 1 120); do
  run_sudo "$FIRST_MASTER" "export KUBECONFIG=/etc/kubernetes/admin.conf && cilium status --wait 2>&1 | grep -q 'Cilium:.*OK'" 2>/dev/null && { echo "Cilium ready!"; break; }
  [ "$i" -eq 120 ] && echo "WARN: Cilium not fully ready after 20 min, continuing..."
  sleep 10
done

echo "========================================="
echo " 7. INSTALL METALLB"
echo "========================================="
run_sudo "$FIRST_MASTER" "
export KUBECONFIG=/etc/kubernetes/admin.conf
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/${METALLB_VERSION}/config/manifests/metallb-native.yaml 2>&1
sleep 15
kubectl delete validatingwebhookconfiguration metallb-webhook-configuration 2>/dev/null || true

cat > /tmp/metallb.yaml << 'MLEOF'
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: default-pool
  namespace: metallb-system
spec:
  addresses:
    - ${METALLB_RANGE}
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: default-l2-advert
  namespace: metallb-system
spec:
  ipAddressPools:
    - default-pool
MLEOF
    kubectl apply -f /tmp/metallb.yaml 2>&1

# speaker — DaemonSet: обязан работать и на storage-нодах после их тейна
# node.longhorn.io/role=storage:NoSchedule. Ставится kubectl apply из
# upstream-манифеста, поэтому патч живёт до следующего apply.
kubectl -n metallb-system get ds speaker -o jsonpath='{.spec.template.spec.tolerations[*].key}' 2>/dev/null \
  | grep -qw node.longhorn.io/role || \
  kubectl -n metallb-system patch ds speaker --type=json \
    -p '[{\"op\":\"add\",\"path\":\"/spec/template/spec/tolerations/-\",\"value\":{\"key\":\"node.longhorn.io/role\",\"operator\":\"Equal\",\"value\":\"storage\",\"effect\":\"NoSchedule\"}}]'
echo 'MetalLB ready'
"

echo "Installing helm on first master..."
run_sudo "$FIRST_MASTER" "
if which helm &>/dev/null; then
  echo 'helm already installed'
else
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 -o /tmp/get_helm.sh && sudo bash /tmp/get_helm.sh
fi
"

echo "========================================="
echo " 8. JOIN OTHER MASTERS"
echo "========================================="
echo "Generating join command for masters..."
JOIN_MASTER_CMD=$(run_sudo "$FIRST_MASTER" "
  TOKEN=\$(kubeadm token create 2>/dev/null)
  HASH=\$(openssl x509 -pubkey -in /etc/kubernetes/pki/ca.crt | openssl rsa -pubin -outform der 2>/dev/null | openssl dgst -sha256 -hex | sed 's/.* //')
  CERT_KEY=\$(kubeadm init phase upload-certs --upload-certs 2>/dev/null | tail -1)
  echo \"kubeadm join ${LB_IP}:6443 --token \${TOKEN} --discovery-token-ca-cert-hash sha256:\${HASH} --control-plane --certificate-key \${CERT_KEY}\"
")

for ip in $MASTER_IPS; do
  if [ "$ip" != "$FIRST_MASTER" ]; then
    echo "Joining master $ip..."
    run_sudo "$ip" "
      kubeadm reset --force 2>/dev/null || true
      rm -rf /etc/kubernetes/ /var/lib/etcd /var/lib/kubelet/* /home/${VM_USER}/.kube /etc/cni/net.d/*
      systemctl restart containerd
      sleep 5
      ${JOIN_MASTER_CMD}
    " 2>&1 | tail -5
    echo "Waiting 30s before joining next master (etcd learner limit)..."
    sleep 30
  fi
done

echo "========================================="
echo " 9. JOIN WORKERS & STORAGE"
echo "========================================="
echo "Generating join command for workers..."
JOIN_CMD=$(run_sudo "$FIRST_MASTER" "
  TOKEN=\$(kubeadm token create 2>/dev/null)
  HASH=\$(openssl x509 -pubkey -in /etc/kubernetes/pki/ca.crt | openssl rsa -pubin -outform der 2>/dev/null | openssl dgst -sha256 -hex | sed 's/.* //')
  echo \"kubeadm join ${LB_IP}:6443 --token \${TOKEN} --discovery-token-ca-cert-hash sha256:\${HASH}\"
")

for ip in $WORKER_IPS $STORAGE_IPS; do
  echo "Joining $ip..."
  run_sudo "$ip" "
    kubeadm reset --force 2>/dev/null || true
    rm -rf /etc/kubernetes/ /var/lib/kubelet/* /home/${VM_USER}/.kube /etc/cni/net.d/*
    systemctl restart containerd
    sleep 5
    ${JOIN_CMD}
  " 2>&1 | tail -5
done

echo "Waiting for all nodes Ready..."
TOTAL_NODES=$(echo "$MASTER_IPS $WORKER_IPS $STORAGE_IPS" | wc -w)
for i in $(seq 1 20); do
  READY=$(run_sudo "$FIRST_MASTER" "kubectl --kubeconfig=/etc/kubernetes/admin.conf get nodes --no-headers 2>/dev/null | grep -c Ready" 2>/dev/null || echo "0")
  echo "  Ready: $READY / $TOTAL_NODES"
  [ "$READY" -ge "$TOTAL_NODES" ] && break
  sleep 10
done
if [ "$READY" -lt "$TOTAL_NODES" ]; then
  echo "WARN: Only $READY/$TOTAL_NODES nodes Ready after timeout"
  run_sudo "$FIRST_MASTER" "kubectl --kubeconfig=/etc/kubernetes/admin.conf get nodes -o wide 2>&1" || true
fi

echo "========================================="
echo " 9b. NODE ROLE LABELS"
echo "========================================="
# Лейблы ролей — конвенция Kubernetes: пустое значение
# (node-role.kubernetes.io/<role>=), поэтому в nodeSelector тоже нужен "".
# Имя ноды — hostname VM, а не IP, поэтому резолвим его через ssh.
for ip in $WORKER_IPS; do
  NODE_NAME=$(run_sudo "$ip" "hostname" | tail -1)
  run_sudo "$FIRST_MASTER" "kubectl --kubeconfig=/etc/kubernetes/admin.conf label node $NODE_NAME node-role.kubernetes.io/worker= --overwrite" 2>&1 | tail -1
done
for ip in $STORAGE_IPS; do
  NODE_NAME=$(run_sudo "$ip" "hostname" | tail -1)
  run_sudo "$FIRST_MASTER" "kubectl --kubeconfig=/etc/kubernetes/admin.conf label node $NODE_NAME node-role.kubernetes.io/storage= node.longhorn.io/role=storage --overwrite" 2>&1 | tail -1
done

echo "========================================="
echo "10. LONGHORN PREREQUISITES ON STORAGE NODES"
echo "========================================="
LH_SCRIPT="#!/bin/bash
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -y 2>&1 | tail -1
apt-get install -y open-iscsi nfs-common util-linux 2>&1 | tail -1
systemctl enable --now iscsid 2>/dev/null || true
modprobe iscsi_tcp 2>/dev/null || true
echo 'Longhorn prereqs ready'
"

for ip in $STORAGE_IPS; do
  echo "Longhorn prereqs on $ip..."
  wait_apt "$ip"
  put_script "$ip" "$LH_SCRIPT"
done

echo "========================================="
echo "11. LONGHORN"
echo "========================================="
for ip in $STORAGE_IPS; do
    # Имя ноды — hostname VM, а не IP (kubectl label node <ip> не работает).
    NODE_NAME=$(run_sudo "$ip" "hostname" | tail -1)
    run_sudo "$FIRST_MASTER" "
    kubectl --kubeconfig=/etc/kubernetes/admin.conf label node $NODE_NAME node.longhorn.io/create-default-disk=true --overwrite 2>/dev/null || true
    kubectl --kubeconfig=/etc/kubernetes/admin.conf taint node $NODE_NAME node.longhorn.io/role=storage:NoSchedule --overwrite 2>/dev/null || true
  "
done

run_sudo "$FIRST_MASTER" "
export PATH=\$PATH:/usr/local/bin
for i in \$(seq 1 5); do
  helm repo add longhorn https://charts.longhorn.io 2>&1 && break
  echo 'Retrying helm repo add longhorn...' && sleep 15
done
helm repo update 2>&1
helm upgrade --install longhorn longhorn/longhorn \
  --namespace longhorn-system --create-namespace \
  --version ${LONGHORN_VERSION} \
  --set defaultSettings.defaultReplicaCount=3 \
  --set persistence.defaultClass=true \
  --set persistence.defaultFsType=ext4 \
  --set persistence.reclaimPolicy=Delete \
  --set 'longhornManager.tolerations[0].key=node.longhorn.io/role' \
  --set 'longhornManager.tolerations[0].operator=Equal' \
  --set 'longhornManager.tolerations[0].value=storage' \
  --set 'longhornManager.tolerations[0].effect=NoSchedule' \
  --set 'instanceManager.tolerations[0].key=node.longhorn.io/role' \
  --set 'instanceManager.tolerations[0].operator=Equal' \
  --set 'instanceManager.tolerations[0].value=storage' \
  --set 'instanceManager.tolerations[0].effect=NoSchedule' \
  --set 'engine.tolerations[0].key=node.longhorn.io/role' \
  --set 'engine.tolerations[0].operator=Equal' \
  --set 'engine.tolerations[0].value=storage' \
  --set 'engine.tolerations[0].effect=NoSchedule' \
  --set 'replica.tolerations[0].key=node.longhorn.io/role' \
  --set 'replica.tolerations[0].operator=Equal' \
  --set 'replica.tolerations[0].value=storage' \
  --set 'replica.tolerations[0].effect=NoSchedule' \
  --set 'csi.tolerations[0].key=node.longhorn.io/role' \
  --set 'csi.tolerations[0].operator=Equal' \
  --set 'csi.tolerations[0].value=storage' \
  --set 'csi.tolerations[0].effect=NoSchedule' 2>&1
echo 'Longhorn ready'

# csi-plugin и engine-image-* создаёт longhorn-manager, а НЕ Helm: значения
# csi.tolerations / engine.tolerations до этих DaemonSet'ов не доходят.
# Без tolerations они не сядут на тейнутые storage-ноды, и Longhorn перестанет
# размещать там реплики (EngineImage.status.nodeDeploymentMap[node]=false).
kubectl --kubeconfig=/etc/kubernetes/admin.conf -n longhorn-system patch \
  settings.longhorn.io taint-toleration --type=merge \
  -p '{\"value\":\"node.longhorn.io/role=storage:NoSchedule\"}' 2>/dev/null || true

for i in \$(seq 1 30); do
  DS_LIST=\$(kubectl --kubeconfig=/etc/kubernetes/admin.conf -n longhorn-system get ds \
    -l longhorn.io/component=engine-image -o jsonpath='{range .items[*]}{.metadata.name}{\" \"}{end}' 2>/dev/null)
  [ -n \"\$DS_LIST\" ] && break
  sleep 10
done

for ds in \$DS_LIST longhorn-csi-plugin; do
  kubectl --kubeconfig=/etc/kubernetes/admin.conf -n longhorn-system get ds \"\$ds\" \
    -o jsonpath='{.spec.template.spec.tolerations[*].key}' 2>/dev/null \
    | grep -qw node.longhorn.io/role && continue
  kubectl --kubeconfig=/etc/kubernetes/admin.conf -n longhorn-system patch ds \"\$ds\" --type=json \
    -p '[{\"op\":\"add\",\"path\":\"/spec/template/spec/tolerations/-\",\"value\":{\"key\":\"node.longhorn.io/role\",\"operator\":\"Equal\",\"value\":\"storage\",\"effect\":\"NoSchedule\"}}]' 2>/dev/null || true
done
echo 'Longhorn storage tolerations ensured'

# Create longhorn-2rep StorageClass (2 replicas, used by most apps)
kubectl --kubeconfig=/etc/kubernetes/admin.conf apply -f - << 'SHEOF'
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: longhorn-2rep
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: driver.longhorn.io
allowVolumeExpansion: true
parameters:
  numberOfReplicas: "2"
  staleReplicaTimeout: "30"
  fromBackup: ""
  fsType: ext4
  dataLocality: disabled
SHEOF
# Remove default from longhorn (will be replaced by longhorn-2rep)
kubectl annotate sc longhorn storageclass.kubernetes.io/is-default-class- 2>/dev/null || true
echo 'longhorn-2rep StorageClass created as default'
"

echo "========================================="
echo "12. CERT-MANAGER"
echo "========================================="
echo "Installing cert-manager via static manifest..."
run_sudo "$FIRST_MASTER" "
for i in \$(seq 1 5); do
  kubectl --kubeconfig=/etc/kubernetes/admin.conf apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.16.2/cert-manager.yaml 2>&1 | tail -3 && break
  echo 'Retrying cert-manager install...' && sleep 15
done

echo 'Waiting 30s for webhook to start...'
sleep 30

kubectl --kubeconfig=/etc/kubernetes/admin.conf delete validatingwebhookconfiguration cert-manager-webhook 2>/dev/null || true

# Create cloudflare API token secret and DNS-01 ClusterIssuer for wildcard certs
kubectl --kubeconfig=/etc/kubernetes/admin.conf create secret generic cloudflare-api-token -n cert-manager --from-literal=api-token=${CLOUDFLARE_API_TOKEN} --dry-run=client -o yaml | kubectl apply -f - 2>/dev/null

kubectl --kubeconfig=/etc/kubernetes/admin.conf apply --validate=false -f - 2>/dev/null << YEOF
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: ${CERT_EMAIL}
    privateKeySecretRef:
      name: letsencrypt-prod-account-key
    solvers:
    - dns01:
        cloudflare:
          apiTokenSecretRef:
            name: cloudflare-api-token
            key: api-token
YEOF
echo 'cert-manager + DNS-01 ClusterIssuer ready'
"

echo "========================================="
echo "13. TRAEFIK INGRESS"
echo "========================================="
run_sudo "$FIRST_MASTER" "
export PATH=\$PATH:/usr/local/bin
for i in \$(seq 1 5); do
  helm repo add traefik https://traefik.github.io/charts 2>&1 && break
  echo 'Retrying helm repo add traefik...' && sleep 15
done
helm repo update 2>&1
helm upgrade --install traefik traefik/traefik \
  --namespace traefik --create-namespace \
  --version ${TRAEFIK_VERSION} \
  --set service.spec.type=LoadBalancer \
  --set service.spec.externalTrafficPolicy=Local \
  --set service.annotations.'metallb\\.universe\\.tf/address-pool'=default-pool \
  --set ingressClass.enabled=true \
  --set ingressClass.isDefaultClass=true \
  --set providers.kubernetesIngress.publishedService.enabled=true \
  --set ports.websecure.tls.enabled=true \
  --set-string entryPoints.web.http.redirections.entrypoint.to=websecure \
  --set-string entryPoints.web.http.redirections.entrypoint.scheme=https \
  --set api.dashboard=true \
  --set ingressRoute.dashboard.enabled=true \
  --set 'ingressRoute.dashboard.entryPoints[0]=websecure' \
  --set 'ingressRoute.dashboard.services[0].name=api@internal' \
  --set 'ingressRoute.dashboard.services[0].kind=TraefikService' \
  --set 'ingressRoute.dashboard.tls.secretName=traefik-dashboard-tls' 2>&1

# --- Traefik Dashboard TLS Certificate ---
kubectl --kubeconfig=/etc/kubernetes/admin.conf apply -f - <<'CERTEOF'
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: traefik-dashboard-tls
  namespace: traefik
spec:
  secretName: traefik-dashboard-tls
  issuerRef:
    name: letsencrypt-prod
    kind: ClusterIssuer
  commonName: traefik.example.com
  dnsNames:
    - traefik.example.com
CERTEOF
echo 'Traefik dashboard TLS Certificate created'

for i in \$(seq 1 30); do
  IP=\$(kubectl --kubeconfig=/etc/kubernetes/admin.conf -n traefik get service traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
  if [ -n \"\$IP\" ]; then
    echo \"Traefik LoadBalancer IP: \$IP\"
    break
  fi
  sleep 5
done
"

echo "========================================="
echo "14. METRICS-SERVER"
echo "========================================="
run_sudo "$FIRST_MASTER" "
export KUBECONFIG=/home/${VM_USER}/.kube/config
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml 2>&1
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p='[{\"op\":\"add\",\"path\":\"/spec/template/spec/containers/0/args/-\",\"value\":\"--kubelet-insecure-tls\"}]' 2>&1
kubectl wait -n kube-system --for=condition=available deployment/metrics-server --timeout=120s 2>&1 || true
echo 'metrics-server ready'
"

echo "========================================="
echo "15. FINAL STATUS"
echo "========================================="
sleep 15
run_sudo "$FIRST_MASTER" "kubectl --kubeconfig=/etc/kubernetes/admin.conf get nodes -o wide"
run_sudo "$FIRST_MASTER" "kubectl --kubeconfig=/etc/kubernetes/admin.conf get pods -A 2>/dev/null | head -30"

echo ""
echo "--- Copying kubeconfig to local host ---"
KUBECONFIG_DIR="${HOME:-$(echo ~)}/.kube"
mkdir -p "$KUBECONFIG_DIR"
scp $SSH_OPTS ${VM_USER}@${FIRST_MASTER}:/home/${VM_USER}/.kube/config "$KUBECONFIG_DIR/home_k8s_config" 2>/dev/null || \
  ssh $SSH_OPTS ${VM_USER}@${FIRST_MASTER} "sudo cat /etc/kubernetes/admin.conf" > "$KUBECONFIG_DIR/home_k8s_config" 2>/dev/null
if [ -f "$KUBECONFIG_DIR/home_k8s_config" ]; then
  chmod 600 "$KUBECONFIG_DIR/home_k8s_config"
  echo "Kubeconfig saved to $KUBECONFIG_DIR/home_k8s_config"
  echo "Use: export KUBECONFIG=$KUBECONFIG_DIR/home_k8s_config"
else
  echo "WARNING: Could not copy kubeconfig"
fi

echo ""
echo "========================================="
echo "  CLUSTER READY!"
echo "========================================="
echo "Master: $FIRST_MASTER"
echo "LB: $LB_IP"
echo "Connect: ssh -i $SSH_KEY ${VM_USER}@$FIRST_MASTER"
echo "App install: ansible-playbook ansible/playbooks/k8s_apps.yml"
echo "Kubeconfig: export KUBECONFIG=${KUBECONFIG_DIR}/home_k8s_config"
echo "========================================="
