#!/usr/bin/env bash
# Ajoute ou remplace un secret dans /opt/goodfood/secrets.env sur le serveur, puis met la
# stack à jour. La valeur est lue dans le presse-papier (pbpaste) : elle n'apparaît ni dans
# la ligne de commande, ni dans l'historique, ni dans les journaux.
#
#   (copier la valeur)  scripts/set-secret.sh STRIPE_SECRET_KEY
#   (copier la valeur)  scripts/set-secret.sh STRIPE_WEBHOOK_SECRET
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

name=${1:?nom du secret (ex. STRIPE_SECRET_KEY)}
[[ $name =~ ^[A-Z][A-Z0-9_]*$ ]] || { echo "Nom invalide : $name" >&2; exit 2; }

value=$(pbpaste | tr -d '\r\n')
[[ -n $value ]] || { echo "Presse-papier vide" >&2; exit 2; }
[[ $value =~ ^[A-Za-z0-9_.!-]+$ ]] || { echo "Caractères inattendus dans la valeur : copie à vérifier" >&2; exit 2; }

printf '%s=%s\n' "$name" "$value" |
  admin_ssh "sudo sh -c 'umask 077; f=/opt/goodfood/secrets.env; grep -v \"^$name=\" \$f > \$f.new || true; cat >> \$f.new; mv \$f.new \$f'"
echo "$name enregistré (${value:0:6}…). Mise à jour de la stack :"
admin_ssh "sudo /opt/goodfood/deploy.sh all" | tail -3
