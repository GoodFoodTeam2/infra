#!/usr/bin/env bash
# Pilotage du serveur de production.
#
#   scripts/server.sh check-storage vérifie le chiffrement EBS des volumes Docker
#   scripts/server.sh status      état de l'EC2, des conteneurs et des URL publiques
#   scripts/server.sh start|stop  démarre / arrête l'EC2 (la stack redémarre seule)
#   scripts/server.sh logs <svc>  journaux d'un conteneur (auth, kong, order, front-web...)
#   scripts/server.sh config      envoie deploy/ (compose + deploy.sh) et met la stack à jour
#   scripts/server.sh shell       shell sur le serveur (ec2-user)
#   scripts/server.sh secrets     affiche les secrets générés sur le serveur
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

cmd=${1:-status}
case "$cmd" in
  start)
    exec "$(dirname "$0")/start.sh"
    ;;
  stop)
    aws ec2 stop-instances --region "$(region)" --instance-ids "$(instance_id)" >/dev/null
    aws ec2 wait instance-stopped --region "$(region)" --instance-ids "$(instance_id)"
    echo "Serveur arrêté."
    ;;
  status)
    state=$(aws ec2 describe-instances --region "$(region)" --instance-ids "$(instance_id)" \
      --query 'Reservations[0].Instances[0].State.Name' --output text)
    echo "EC2 : $state"
    if [[ $state == running ]]; then
      admin_ssh "docker ps -a --format 'table {{.Names}}\t{{.Status}}' | sort; echo; free -m | head -2; df -h / | tail -1"
      ip=$(public_ip)
      for url in "http://$ip" "http://$ip:8080" "http://$ip:8000/catalogue/v1/health" \
        "http://$ip:8000/order/v1/health" "http://$ip:8000/delivery/v1/health"; do
        printf '%-45s %s\n' "$url" "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" || echo ERR)"
      done
    fi
    ;;
  check-storage)
    region_name=$(region)
    server_id=$(instance_id)
    root_device=$(aws ec2 describe-instances --region "$region_name" --instance-ids "$server_id" \
      --query 'Reservations[0].Instances[0].RootDeviceName' --output text)
    [[ -n $root_device && $root_device != None ]] || { echo "Périphérique racine introuvable." >&2; exit 1; }
    root_encrypted=$(aws ec2 describe-volumes --region "$region_name" \
      --filters "Name=attachment.instance-id,Values=$server_id" "Name=attachment.device,Values=$root_device" \
      --query 'Volumes[0].Encrypted' --output text)
    [[ $root_encrypted == True || $root_encrypted == true ]] || {
      echo "Chiffrement du volume EBS racine non confirmé." >&2
      exit 1
    }
    check_mounts=$(cat <<'SH'
set -eu
for volume in auth-db-data auth-data-protection catalogue-db-data mongo-data event-bus-data; do
  mountpoint=$(docker volume inspect --format '{{.Mountpoint}}' "goodfood_$volume")
  if [ "$(findmnt -n -o TARGET --target "$mountpoint")" != / ]; then
    echo "$volume : stockage distinct du volume racine EBS." >&2
    exit 1
  fi
done
SH
)
    admin_ssh "sudo bash -c $(printf '%q' "$check_mounts")" || exit 1
    echo "Les volumes GoodFood contrôlés résident sur le volume EBS racine chiffré."
    ;;
  logs)
    svc=${2:?service (auth, kong, catalogue, order, delivery, reporting, front-web...)}
    admin_ssh "docker logs --tail ${3:-100} goodfood-$svc-1 2>&1"
    ;;
  config)
    tar -czf - -C "$ROOT/deploy" docker-compose.yml deploy.sh | admin_ssh "sudo /opt/goodfood/deploy.sh config"
    ;;
  shell)
    admin_ssh
    ;;
  secrets)
    admin_ssh "sudo cat /opt/goodfood/secrets.env"
    ;;
  *)
    sed -n '2,9p' "$0"
    exit 2
    ;;
esac
