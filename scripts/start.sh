#!/usr/bin/env bash
# Démarre le serveur GoodFood après « Start Lab » et attend que l'application réponde.
# Ne demande que l'AWS CLI et les identifiants du Learner Lab (ni Terraform, ni clé SSH) :
# utilisable par toute l'équipe.
#
#   scripts/start.sh
#
# Identifiants : Learner Lab > AWS Details > AWS CLI > Show, bloc collé dans ~/.aws/credentials
# (à refaire à chaque session).
#
# Le Learner Lab arrête le serveur à la fin de chaque session (~4 h) et « Start Lab » ne le
# redémarre pas. k3s et toute l'application repartent seuls avec le nœud (~2 min).
set -euo pipefail

REGION=${AWS_REGION:-us-east-1}
NAME=${GOODFOOD_INSTANCE:-goodfood-k8s}   # nœud k3s (prod depuis la bascule)
CREDENTIALS=${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}
TIMEOUT_S=300

# Le « [ » de « [default] » se perd parfois au copier-coller : réparé ici
if [[ -f $CREDENTIALS && $(head -1 "$CREDENTIALS" | tr -d '\r') == 'default]' ]]; then
  tmp=$(mktemp)
  { echo '[default]'; tail -n +2 "$CREDENTIALS"; } >"$tmp"
  cat "$tmp" >"$CREDENTIALS"
  rm -f "$tmp"
  echo "==> « [default] » réparé dans $CREDENTIALS"
fi

if ! aws sts get-caller-identity >/dev/null 2>&1; then
  cat >&2 <<EOF
Identifiants AWS absents ou expirés.
  1. Learner Lab : « Start Lab », attendre le voyant vert
  2. AWS Details > AWS CLI > Show : copier le bloc
  3. le coller dans $CREDENTIALS (remplacer tout le contenu), puis relancer scripts/start.sh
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
