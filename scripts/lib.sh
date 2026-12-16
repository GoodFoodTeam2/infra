#!/usr/bin/env bash
# Fonctions communes aux scripts (sourcé, pas exécuté).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF_DIR="$ROOT/terraform"
ADMIN_KEY="${ADMIN_KEY:-$HOME/.ssh/goodfood_admin}"

tf_output() {
  terraform -chdir="$TF_DIR" output -raw "$1"
}

instance_id() { tf_output instance_id; }
region() { tf_output region; }
public_ip() { tf_output public_ip; }

# SSH administrateur (ec2-user, membre du groupe docker)
admin_ssh() {
  ssh -i "$ADMIN_KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 \
    "ec2-user@$(public_ip)" "$@"
}
