#!/usr/bin/env bash
# Après `terraform apply` (et une fois le serveur démarré) : secret et variables
# d'organisation GitHub lus par les workflows de déploiement, et accès des dépôts de
# l'organisation au workflow réutilisable de infra.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

ORG=${ORG:-GoodFoodTeam2}
HOST=$(public_ip)

echo "Clé d'hôte du serveur $HOST"
known_hosts=$(ssh-keyscan -T 10 -t ed25519 "$HOST" 2>/dev/null)
[[ -n $known_hosts ]] || { echo "Serveur injoignable en SSH" >&2; exit 1; }

echo "Secret d'organisation DEPLOY_SSH_KEY (dépôts privés)"
gh secret set DEPLOY_SSH_KEY --org "$ORG" --visibility private <"$HOME/.ssh/goodfood_deploy"

echo "Variables d'organisation"
gh variable set GOODFOOD_HOST --org "$ORG" --visibility private --body "$HOST"
gh variable set GOODFOOD_SSH_KNOWN_HOSTS --org "$ORG" --visibility private --body "$known_hosts"

echo "Workflow réutilisable de $ORG/infra accessible aux dépôts de l'organisation"
gh api -X PUT "repos/$ORG/infra/actions/permissions/access" -f access_level=organization
