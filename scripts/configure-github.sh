#!/usr/bin/env bash
# Après `terraform apply` (serveur démarré) : secret et variables lus par les workflows de
# déploiement, dans chaque dépôt (plan GitHub Free : les secrets et variables d'organisation
# ne sont pas transmis aux dépôts privés), et accès des dépôts de l'organisation au
# workflow réutilisable de infra. À relancer si l'IP ou la clé du serveur change.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

ORG=${ORG:-GoodFoodTeam2}
REPOS=(infra auth catalogue order delivery reporting gateway front-web front-admin)
# Prod : nœud k3s (IP fixe 184.194.84.45), depuis la bascule vers Kubernetes
HOST=$(terraform -chdir="$ROOT/k8s/terraform" output -raw public_ip)

echo "Clé d'hôte du serveur $HOST"
known_hosts=$(ssh-keyscan -T 10 -t ed25519 "$HOST" 2>/dev/null | grep -v '^#')
[[ -n $known_hosts ]] || { echo "Serveur injoignable en SSH" >&2; exit 1; }

for repo in "${REPOS[@]}"; do
  echo "$ORG/$repo"
  gh secret set DEPLOY_SSH_KEY -R "$ORG/$repo" <"$HOME/.ssh/goodfood_deploy"
  gh variable set GOODFOOD_HOST -R "$ORG/$repo" --body "$HOST"
  gh variable set GOODFOOD_SSH_KNOWN_HOSTS -R "$ORG/$repo" --body "$known_hosts"
done

echo "Workflow réutilisable de $ORG/infra accessible aux dépôts de l'organisation"
gh api -X PUT "repos/$ORG/infra/actions/permissions/access" -f access_level=organization
