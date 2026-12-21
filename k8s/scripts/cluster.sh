#!/usr/bin/env bash
# Accès au cluster k3s GoodFood. L'API Kubernetes n'est pas exposée : tout passe par SSH.
#
#   k8s/scripts/cluster.sh start        démarre le nœud après « Start Lab » (Learner Lab)
#   k8s/scripts/cluster.sh kubeconfig   écrit ~/.kube/goodfood-k3s.yaml (API sur 127.0.0.1:16443)
#   k8s/scripts/cluster.sh tunnel       ouvre le tunnel SSH vers l'API (laisser tourner)
#   k8s/scripts/cluster.sh headlamp     ouvre Headlamp sur http://localhost:4466 (laisser tourner)
#   k8s/scripts/cluster.sh token        jeton de connexion Headlamp / k9s (lecture seule)
#   k8s/scripts/cluster.sh viewers      installe les clés de k8s/access/viewers/*.pub (accès équipe)
#   k8s/scripts/cluster.sh status       état du nœud et des pods
#   k8s/scripts/cluster.sh shell        shell sur le nœud
#
# Ensuite, dans un autre terminal : export KUBECONFIG=~/.kube/goodfood-k3s.yaml ; kubectl get pods -A
set -euo pipefail

TF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../terraform" && pwd)"
ADMIN_KEY="${ADMIN_KEY:-$HOME/.ssh/goodfood_admin}"
VIEWERS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../access/viewers" && pwd)"
HEADLAMP_NODEPORT=30446
LOCAL_PORT="${K8S_LOCAL_PORT:-16443}"
KUBECONFIG_OUT="${KUBECONFIG_OUT:-$HOME/.kube/goodfood-k3s.yaml}"

tf_output() { terraform -chdir="$TF_DIR" output -raw "$1"; }

node_ssh() {
  ssh -i "$ADMIN_KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 \
    "ec2-user@$(tf_output public_ip)" "$@"
}

case "${1:-}" in
  start)
    id=$(tf_output instance_id) region=$(tf_output region)
    aws ec2 start-instances --region "$region" --instance-ids "$id" >/dev/null
    aws ec2 wait instance-running --region "$region" --instance-ids "$id"
    echo "==> Nœud démarré, attente de k3s"
    for _ in $(seq 60); do
      grep -q ' Ready ' <<<"$(node_ssh "sudo k3s kubectl get nodes 2>/dev/null" 2>/dev/null)" && break
      sleep 5
    done
    node_ssh "sudo k3s kubectl get nodes"
    ;;
  kubeconfig)
    mkdir -p "$(dirname "$KUBECONFIG_OUT")"
    umask 077
    node_ssh "sudo cat /etc/rancher/k3s/k3s.yaml" |
      sed -e "s#https://127.0.0.1:6443#https://127.0.0.1:$LOCAL_PORT#" \
        -e 's/: default$/: goodfood-k3s/' >"$KUBECONFIG_OUT"
    echo "==> $KUBECONFIG_OUT écrit (contexte goodfood-k3s). Lancer ensuite : $0 tunnel"
    ;;
  tunnel)
    echo "==> API Kubernetes sur https://127.0.0.1:$LOCAL_PORT (Ctrl+C pour fermer)"
    node_ssh -N -L "$LOCAL_PORT:127.0.0.1:6443"
    ;;
  headlamp)
    # NodePort non ouvert sur Internet : tunnel SSH
    port="${HEADLAMP_LOCAL_PORT:-4466}"
    echo "==> Headlamp sur http://localhost:$port (Ctrl+C pour fermer)"
    echo "    Jeton de connexion (lecture seule) : $0 token"
    node_ssh -N -L "$port:127.0.0.1:$HEADLAMP_NODEPORT"
    ;;
  token)
    node_ssh "sudo k3s kubectl -n headlamp get secret goodfood-viewer-token -o jsonpath='{.data.token}' | base64 -d"
    echo
    ;;
  viewers)
    # Utilisateur « viewer » : pas de shell, et chaque clé ne peut ouvrir qu'un tunnel vers
    # Headlamp (ni l'API Kubernetes, ni les bases, ni une session). Remplace toutes les clés.
    keys=$(for f in "$VIEWERS_DIR"/*.pub; do
      [[ -e $f ]] || continue
      printf 'restrict,port-forwarding,permitopen="127.0.0.1:%s" %s\n' "$HEADLAMP_NODEPORT" "$(head -1 "$f")"
    done)
    echo "$keys" | node_ssh "set -e
      id viewer >/dev/null 2>&1 || sudo useradd --create-home --shell /sbin/nologin viewer
      sudo install -d -m 700 -o viewer -g viewer /home/viewer/.ssh
      sudo tee /home/viewer/.ssh/authorized_keys >/dev/null
      sudo chown viewer:viewer /home/viewer/.ssh/authorized_keys
      sudo chmod 600 /home/viewer/.ssh/authorized_keys"
    echo "==> $(grep -c . <<<"$keys" || true) clé(s) viewer installée(s) :"
    for f in "$VIEWERS_DIR"/*.pub; do [[ -e $f ]] && basename "$f"; done
    ;;
  status)
    node_ssh "sudo k3s kubectl get nodes -o wide; echo; sudo k3s kubectl get pods -A; echo; free -m | head -2"
    ;;
  shell)
    node_ssh "${@:2}"
    ;;
  *)
    sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
