#!/usr/bin/env bash
# Headlamp pour l'équipe (lecture seule), sans AWS, Terraform ni clé admin.
#
#   k8s/scripts/headlamp.sh             puis ouvrir http://localhost:4466
#
# Prérequis (une fois) : ssh-keygen -t ed25519 -f ~/.ssh/goodfood_viewer, puis envoyer
# ~/.ssh/goodfood_viewer.pub à l'admin (k8s/access/viewers/README.md). Le jeton de connexion
# Headlamp est donné par l'admin (k8s/scripts/cluster.sh token).
#
# Cette clé ne peut ouvrir que ce tunnel : pas de shell, pas d'accès à l'API Kubernetes.
set -euo pipefail

HOST="${GOODFOOD_K8S_HOST:-44.221.152.181}"   # IP fixe du nœud k3s (Terraform : output public_ip)
KEY="${VIEWER_KEY:-$HOME/.ssh/goodfood_viewer}"
PORT="${HEADLAMP_LOCAL_PORT:-4466}"

echo "==> Headlamp sur http://localhost:$PORT (Ctrl+C pour fermer)"
exec ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 \
  -o ExitOnForwardFailure=yes -N -L "$PORT:127.0.0.1:30446" "viewer@$HOST"
