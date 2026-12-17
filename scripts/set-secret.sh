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

# Espaces, tabulations et retours à la ligne autour de la valeur retirés (copie depuis une page web)
value=$(pbpaste | tr -d '\r\n' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
[[ -n $value ]] || { echo "Presse-papier vide" >&2; exit 2; }

# Diagnostic sans jamais afficher la valeur
if [[ ! $value =~ ^[A-Za-z0-9_.!-]+$ ]]; then
  bad=$(LC_ALL=C tr -d 'A-Za-z0-9_.!-' <<<"$value" | LC_ALL=C od -An -c | tr -s ' ' | head -c 60)
  echo "Valeur refusée (${#value} caractères). Caractères inattendus :$bad" >&2
  echo "Le presse-papier contient-il bien la clé seule (pas la commande ni une ligne de texte) ?" >&2
  exit 2
fi
case $name in
  STRIPE_SECRET_KEY)
    [[ $value == sk_test_* ]] || { echo "Attendu : une clé secrète de test (sk_test_…), reçu : ${value:0:5}…" >&2; exit 2; } ;;
  STRIPE_WEBHOOK_SECRET)
    [[ $value == whsec_* ]] || { echo "Attendu : un secret de webhook (whsec_…), reçu : ${value:0:5}…" >&2; exit 2; } ;;
esac

printf '%s=%s\n' "$name" "$value" |
  admin_ssh "sudo sh -c 'umask 077; f=/opt/goodfood/secrets.env; grep -v \"^$name=\" \$f > \$f.new || true; cat >> \$f.new; mv \$f.new \$f'"
echo "$name enregistré (${value:0:6}…). Mise à jour de la stack :"
admin_ssh "sudo /opt/goodfood/deploy.sh all" | tail -3
