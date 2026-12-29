#!/usr/bin/env bash
# Installe sur le nœud k3s le déploiement continu (après terraform apply, ou après une
# modification de k8s/node/) :
# - utilisateur « deploy » avec la clé de GitHub Actions (~/.ssh/goodfood_deploy.pub, la même
#   que pour le serveur Docker Compose), limitée à la commande forcée goodfood-ssh ;
# - /opt/goodfood/k8s-deploy.sh (seule commande que « deploy » peut lancer en root) ;
# - manifestes actuels et versions des images en cours (tags.env).
#
#   k8s/scripts/setup-deploy.sh
set -euo pipefail
# tar de macOS : pas d'attributs étendus (avertissements du tar GNU du nœud)
export COPYFILE_DISABLE=1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPLOY_PUB="${DEPLOY_PUB:-$HOME/.ssh/goodfood_deploy.pub}"
CLUSTER="$ROOT/k8s/scripts/cluster.sh"

pub=$(head -1 "$DEPLOY_PUB")
[[ $pub == ssh-* ]] || { echo "Clé publique invalide : $DEPLOY_PUB" >&2; exit 1; }

echo "==> Scripts et utilisateur deploy"
tar --no-xattrs -czf - -C "$ROOT/k8s/node" k8s-deploy.sh goodfood-ssh |
  "$CLUSTER" shell "set -e
    tmp=\$(mktemp -d); tar -xzf - -C \$tmp
    sudo install -d -m 755 /opt/goodfood /opt/goodfood/k8s
    sudo install -m 755 -o root -g root \$tmp/k8s-deploy.sh /opt/goodfood/k8s-deploy.sh
    sudo install -m 755 -o root -g root \$tmp/goodfood-ssh /usr/local/bin/goodfood-ssh
    rm -rf \$tmp
    id deploy >/dev/null 2>&1 || sudo useradd --create-home --shell /bin/bash deploy
    sudo install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
    echo 'command=\"/usr/local/bin/goodfood-ssh\",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty $pub' |
      sudo tee /home/deploy/.ssh/authorized_keys >/dev/null
    sudo chown deploy:deploy /home/deploy/.ssh/authorized_keys
    sudo chmod 600 /home/deploy/.ssh/authorized_keys
    echo 'deploy ALL=(root) NOPASSWD: /opt/goodfood/k8s-deploy.sh' | sudo tee /etc/sudoers.d/goodfood-deploy >/dev/null
    sudo chmod 440 /etc/sudoers.d/goodfood-deploy
    sudo visudo -cq"

echo "==> Versions des images en cours"
"$CLUSTER" shell "sudo /opt/goodfood/k8s-deploy.sh init-tags" </dev/null

echo "==> Manifestes (k8s/manifests/goodfood)"
tar --no-xattrs -czf - -C "$ROOT/k8s/manifests/goodfood" . |
  "$CLUSTER" shell "sudo /opt/goodfood/k8s-deploy.sh config" | tail -3
