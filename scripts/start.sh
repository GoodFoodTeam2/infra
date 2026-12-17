#!/usr/bin/env bash
# Démarre le serveur GoodFood après « Start Lab » et attend que l'application réponde.
# Ne demande que l'AWS CLI et les identifiants du Learner Lab (ni Terraform, ni clé SSH) :
# utilisable par toute l'équipe.
#
#   scripts/start.sh           identifiants déjà dans ~/.aws/credentials
#   scripts/start.sh --paste   (macOS) identifiants copiés depuis AWS Details > AWS CLI > Show
#
# Le Learner Lab arrête le serveur à la fin de chaque session (~4 h) et « Start Lab » ne le
# redémarre pas. La stack (conteneurs Docker) repart seule avec le serveur.
set -euo pipefail

REGION=${AWS_REGION:-us-east-1}
NAME=goodfood-server
CREDENTIALS=${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}
TIMEOUT_S=300

if [[ ${1:-} == --paste ]]; then
  command -v pbpaste >/dev/null || { echo "--paste : macOS seulement (pbpaste)" >&2; exit 2; }
  mkdir -p "$(dirname "$CREDENTIALS")"
  umask 077
  # Le « [ » de « [default] » se perd parfois au copier
  pbpaste | sed '1s/^\[\{0,1\}default\]/[default]/' >"$CREDENTIALS"
  grep -q '^aws_session_token=' "$CREDENTIALS" ||
    { echo "Le presse-papier ne contient pas les identifiants AWS CLI du Learner Lab." >&2; exit 2; }
  echo "==> Identifiants enregistrés dans $CREDENTIALS"
fi

if ! aws sts get-caller-identity >/dev/null 2>&1; then
  cat >&2 <<EOF
Identifiants AWS absents ou expirés.
  1. Learner Lab : « Start Lab », attendre le voyant vert
  2. AWS Details > AWS CLI > Show : copier le bloc
  3. scripts/start.sh --paste   (ou le coller dans $CREDENTIALS)
EOF
  exit 1
fi

read -r id state < <(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:Name,Values=$NAME" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query "Reservations[0].Instances[0].[InstanceId,State.Name]" --output text)
[[ $id != None ]] || { echo "Instance $NAME introuvable dans $REGION." >&2; exit 1; }
echo "==> $NAME ($id) : $state"

if [[ $state == stopping ]]; then
  aws ec2 wait instance-stopped --region "$REGION" --instance-ids "$id"
  state=stopped
fi
if [[ $state == stopped ]]; then
  aws ec2 start-instances --region "$REGION" --instance-ids "$id" >/dev/null
  echo "==> Démarrage du serveur"
fi
aws ec2 wait instance-running --region "$REGION" --instance-ids "$id"
# Elastic IP : adresse fixe, connue une fois l'instance démarrée
ip=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$id" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)

echo "==> Attente de l'application (SQL Server et Kong : ~1 min)"
urls=("http://$ip" "http://$ip:8080")
for svc in catalogue order delivery reporting; do urls+=("http://$ip:8000/$svc/v1/health"); done
deadline=$((SECONDS + TIMEOUT_S))
while :; do
  down=()
  for url in "${urls[@]}"; do
    [[ $(curl -s -o /dev/null -m 5 -w '%{http_code}' "$url") == 200 ]] || down+=("$url")
  done
  ((${#down[@]} == 0)) && break
  if ((SECONDS >= deadline)); then
    echo "Toujours indisponible après $((TIMEOUT_S / 60)) min :" >&2
    printf '  %s\n' "${down[@]}" >&2
    exit 1
  fi
  sleep 5
done

cat <<EOF
==> GoodFood est prêt
  Site client  : http://$ip
  Back-office  : http://$ip:8080
  API (mobile) : http://$ip:8000
EOF
