#!/bin/bash
# =============================================================================
# config.sh — shared config loader for setup-cluster.sh & install.sh
#
# Sources prod.tfvars (or a custom path via TFVARS_FILE) and exports every
# variable as a bash environment variable. Also auto‑detects runtime values
# (SSH key, master IP, ansible inventory).
#
# Usage:
#   source scripts/config.sh
#   source scripts/config.sh /path/to/prod.tfvars
# =============================================================================

# Detect script location (works when sourced or executed)
CONFIG_SOURCE="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd "$(dirname "$CONFIG_SOURCE")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Locate tfvars
if [ -n "$1" ]; then
  TFVARS_FILE="$1"
elif [ -f "$REPO_DIR/configurations/prod.tfvars" ]; then
  TFVARS_FILE="$REPO_DIR/configurations/prod.tfvars"
elif [ -f "$REPO_DIR/terraform.tfvars" ]; then
  TFVARS_FILE="$REPO_DIR/terraform.tfvars"
else
  TFVARS_FILE=""
fi

# Parse tfvars (format: key = "value")
if [ -n "$TFVARS_FILE" ] && [ -f "$TFVARS_FILE" ]; then
  while IFS='=' read -r raw_key raw_value; do
    # trim key
    raw_key="${raw_key#"${raw_key%%[![:space:]]*}"}"
    raw_key="${raw_key%"${raw_key##*[![:space:]]}"}"
    [[ -z "$raw_key" ]] && continue
    # skip comments
    case "$raw_key" in \#*) continue ;; esac

    # trim leading whitespace from value
    raw_value="${raw_value#"${raw_value%%[![:space:]]*}"}"

    # extract first quoted string or first word (for booleans/numbers)
    value=""
    if [[ "$raw_value" =~ ^\"(.*)\" ]]; then
      # value is quoted - extract between quotes
      value="${BASH_REMATCH[1]}"
    elif [[ "$raw_value" =~ ^([^\ \"\']+) ]]; then
      # value is unquoted (boolean/number) - extract first word
      value="${BASH_REMATCH[1]}"
    fi

    if [ -n "$raw_key" ] && [ -n "$value" ]; then
      export "${raw_key}=${value}"
    fi
  done < <(grep '=' "$TFVARS_FILE" | grep -v '^\s*#')
fi

# --- Dynamic detection of runtime values ---

# SSH user — must be passed as env var from Terraform (vm_user in prod.tfvars)
VM_USER="${vm_user:-${VM_USER}}"

# SSH private key – auto-detect from terraform-generated keys
if [ -z "${SSH_KEY:-}" ] || [ ! -f "${SSH_KEY:-}" ]; then
  SSH_KEY=""
  for f in /tmp/ansible_ssh_key_*; do
    [ -f "$f" ] && SSH_KEY="$f" && break
  done
fi
# Fallback to repo key if still not found
if [ -z "$SSH_KEY" ] || [ ! -f "$SSH_KEY" ]; then
  SSH_KEY="$REPO_DIR/ssh-keys/id_rsa"
fi
# Last resort: scan all tmp keys sorted by time
if [ ! -f "$SSH_KEY" ]; then
  SSH_KEY=$(ls -t /tmp/ansible_ssh_key_* 2>/dev/null | head -1)
fi
if [ -n "$SSH_KEY" ] && [ -f "$SSH_KEY" ]; then
  chmod 600 "$SSH_KEY" 2>/dev/null || true
fi

SSH_OPTS="-i $SSH_KEY -o StrictHostKeyChecking=no -o ConnectTimeout=10"

# Master IP — from ansible inventory or default
ANSIBLE_INVENTORY="$REPO_DIR/ansible/inventory/k8s_inventory.ini"
FIRST_MASTER="${FIRST_MASTER:-}"
if [ -z "$FIRST_MASTER" ] && [ -f "$ANSIBLE_INVENTORY" ]; then
  FIRST_MASTER=$(grep '\[k8s_master\]' -A 1 "$ANSIBLE_INVENTORY" | tail -1 | awk '{print $1}')
fi
# Fallback: derive from tfvars
if [ -z "$FIRST_MASTER" ]; then
  ip_start="${ip_address_start:-10.0.0}"
  master_start="${master_node_ip_start:-122}"
  FIRST_MASTER="${ip_start}.${master_start}"
fi

# LB IP
LB_IP="${LB_IP:-}"
if [ -z "$LB_IP" ]; then
  ip_start="${ip_address_start:-10.0.0}"
  lb_start="${load_balancer_ip:-200}"
  LB_IP="${ip_start}.${lb_start}"
fi

# VM name prefix (k8s-cluster by default)
VM_NAME_PREFIX="${vm_name_prefix:-${VM_NAME_PREFIX:-k8s-cluster}}"

# Home directory of the VM user (used for kubeconfig paths on remote)
VM_HOME="/home/$VM_USER"

export VM_USER VM_HOME SSH_KEY SSH_OPTS FIRST_MASTER LB_IP VM_NAME_PREFIX
export REPO_DIR SCRIPT_DIR TFVARS_FILE
