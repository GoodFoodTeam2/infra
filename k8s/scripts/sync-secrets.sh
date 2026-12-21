#!/usr/bin/env bash
# Copie les secrets de la prod Docker Compose (/opt/goodfood/secrets.env) dans le Secret
# goodfood/goodfood-secrets du cluster. Mêmes mots de passe et même clé JWT : les données
# migrées depuis la prod restent lisibles et les jetons déjà émis restent valides.
#
#   k8s/scripts/sync-secrets.sh
#
# Les valeurs passent d'un serveur à l'autre par SSH (entrée standard), sans être affichées
# ni écrites sur le poste.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ADMIN_KEY="${ADMIN_KEY:-$HOME/.ssh/goodfood_admin}"
SSH=(ssh -i "$ADMIN_KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)

prod_ip=$(terraform -chdir="$ROOT/terraform" output -raw public_ip)
k8s_ip=$(terraform -chdir="$ROOT/k8s/terraform" output -raw public_ip)

"${SSH[@]}" "ec2-user@$prod_ip" "sudo cat /opt/goodfood/secrets.env" </dev/null |
  "${SSH[@]}" "ec2-user@$k8s_ip" "sudo k3s kubectl -n goodfood create secret generic goodfood-secrets \
      --from-env-file=/dev/stdin --dry-run=client -o yaml | sudo k3s kubectl apply -f - >/dev/null
    sudo k3s kubectl -n goodfood get secret goodfood-secrets -o go-template='{{range \$k, \$v := .data}}{{\$k}}{{\"\\n\"}}{{end}}'"
echo "==> Secret goodfood/goodfood-secrets à jour (clés ci-dessus, valeurs non affichées)"
