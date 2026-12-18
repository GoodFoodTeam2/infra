#!/usr/bin/env bash
# Ajoute ou remplace un secret dans /opt/goodfood/secrets.env sur le serveur, puis met la
# stack à jour. Lit la valeur sur l’entrée standard ou, sur macOS en mode
# interactif, dans le presse-papier.
#
#   scripts/set-secret.sh STRIPE_SECRET_KEY < fichier-secret
#   scripts/set-secret.sh STRIPE_WEBHOOK_SECRET < fichier-secret
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

name=${1:?nom du secret (ex. STRIPE_SECRET_KEY)}
[[ $name =~ ^[A-Z][A-Z0-9_]*$ ]] || { echo "Nom invalide : $name" >&2; exit 2; }

if [[ ! -t 0 ]]; then
  value=$(cat)
elif command -v pbpaste >/dev/null; then
  value=$(pbpaste)
else
  echo "Fournis la valeur par l’entrée standard." >&2
  exit 2
fi
value=$(printf '%s' "$value" | tr -d '\r' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
[[ -n $value ]] || { echo "Valeur vide" >&2; exit 2; }
[[ $value =~ ^[A-Za-z0-9_.!-]+$ ]] || { echo "La valeur contient des caractères inattendus." >&2; exit 2; }

case $name in
  STRIPE_SECRET_KEY)
    [[ $value == sk_test_* ]] || { echo "Attendu : une clé secrète de test (sk_test_…)" >&2; exit 2; } ;;
  STRIPE_WEBHOOK_SECRET)
    [[ $value == whsec_* ]] || { echo "Attendu : un secret de webhook (whsec_…)" >&2; exit 2; } ;;
esac

update_script=$(cat <<'SH'
set -eu
umask 077
dir=/opt/goodfood
file=$dir/secrets.env
name=$1
exec 9>"$dir/secrets.lock"
flock 9
temp=$(mktemp "$dir/secrets.XXXXXX")
trap 'rm -f -- "$temp"' EXIT
if [ -f "$file" ]; then
  sed "/^$name=/d" "$file" >"$temp"
fi
cat >>"$temp"
mv -f -- "$temp" "$file"
SH
)
printf '%s=%s\n' "$name" "$value" |
  admin_ssh "sudo bash -c $(printf '%q' "$update_script") update-secret $name"
echo "$name enregistré. Mise à jour de la stack :"
admin_ssh "sudo /opt/goodfood/deploy.sh all" | tail -3
