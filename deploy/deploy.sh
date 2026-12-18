#!/usr/bin/env bash
# Déploiement sur le serveur GoodFood (root). Appelé par SSH depuis GitHub Actions, via la
# commande forcée de la clé de déploiement (/usr/local/bin/goodfood-ssh), ou à la main.
#
#   deploy.sh <service> <tag>   une image : auth, catalogue, order, delivery, reporting,
#                               gateway, front-web, front-admin. Entrée standard : jeton
#                               GitHub (lecture GHCR), le temps du téléchargement.
#   deploy.sh config            entrée standard : archive .tar.gz de deploy/ (dépôt infra),
#                               installée puis toute la stack mise à jour
#   deploy.sh all               toute la stack (images déjà présentes sur le serveur)
#   deploy.sh status            état des conteneurs
#
# Secrets : générés une fois sur le serveur (/opt/goodfood/secrets.env), jamais ailleurs.
# Versions déployées : /opt/goodfood/tags.env (retour arrière : relancer avec l'ancien tag).

set -euo pipefail

DIR=/opt/goodfood
REGISTRY=ghcr.io/goodfoodteam2

# Tout est dans des fonctions : bash lit le fichier en entier avant d'exécuter main, donc
# remplacer ce script pendant « config » est sans effet sur l'exécution en cours.

compose() {
  docker compose --project-directory "$DIR" --env-file "$DIR/secrets.env" --env-file "$DIR/runtime.env" \
    --env-file "$DIR/tags.env" "$@"
}

ensure_secrets() (
  umask 077
  exec 9>"$DIR/secrets.lock"
  flock 9
  if [[ ! -s $DIR/secrets.env ]]; then
    echo "==> Génération des secrets (première installation)"
    local temp sql
    temp=$(mktemp "$DIR/secrets.XXXXXX")
    trap 'rm -f -- "$temp"' EXIT
    # Mot de passe SQL Server conforme, sans caractère spécial à échapper dans Compose.
    sql="Gf1-$(openssl rand -hex 24)!"
    {
      echo "JWT_SIGNING_KEY=$(openssl rand -hex 32)"
      echo "SQLSERVER_SA_PASSWORD=$sql"
      echo "CATALOGUE_DB_PASSWORD=$(openssl rand -hex 16)"
      echo "EVENT_BUS_PASSWORD=$(openssl rand -hex 16)"
      echo "PAYMENT_WEBHOOK_SECRET=$(openssl rand -hex 24)"
    } >"$temp"
    mv -f -- "$temp" "$DIR/secrets.env"
  fi
  chmod 600 "$DIR/secrets.env"
)

ensure_env() {
  ensure_secrets
  umask 077
  # IP publique (Elastic IP) lue dans les métadonnées de l'instance
  local token ip
  token=$(curl -fsS -X PUT http://169.254.169.254/latest/api/token \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')
  ip=$(curl -fsS -H "X-aws-ec2-metadata-token: $token" \
    http://169.254.169.254/latest/meta-data/public-ipv4)
  printf 'REGISTRY=%s\nPUBLIC_HOST=%s\n' "$REGISTRY" "$ip" >"$DIR/runtime.env"
  touch "$DIR/tags.env"
  umask 022
}

# Kong garde en cache l'échec de résolution d'un service absent à son démarrage (« failure to
# get a peer from the ring-balancer ») : rechargement après chaque déploiement.
reload_gateway() {
  if grep -qx goodfood-kong-1 <<<"$(docker ps --format '{{.Names}}')"; then
    docker exec goodfood-kong-1 kong reload >/dev/null 2>&1 && echo "==> Kong rechargé" || true
  fi
}

status() {
  docker ps -a --filter label=com.docker.compose.project=goodfood \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
}

wait_ready() {
  echo "==> Attente du démarrage"
  local _ pending=""
  for _ in $(seq 1 36); do
    pending=$(docker ps --filter label=com.docker.compose.project=goodfood \
      --format '{{.Names}} {{.Status}}' | grep -E 'starting|unhealthy|Restarting' || true)
    [[ -z $pending ]] && break
    sleep 5
  done
  status
  docker image prune -f >/dev/null
  if [[ -n $pending ]]; then
    echo "Conteneurs pas encore prêts :" >&2
    echo "$pending" >&2
    return 1
  fi
  echo "==> Déploiement terminé"
}

deploy_all() {
  ensure_env
  # Seuls les services dont l'image est présente : au premier déploiement, certaines images
  # ne sont pas encore construites. Les images publiques (bases, RabbitMQ...) sont téléchargées.
  compose pull --ignore-pull-failures --quiet 2>/dev/null || true
  local services=() svc image
  while read -r svc image; do
    if docker image inspect "$image" >/dev/null 2>&1; then
      services+=("$svc")
    else
      echo "   ignoré (image absente) : $image"
    fi
  done < <(compose config --format json | jq -r '.services | to_entries[] | "\(.key) \(.value.image)"')
  compose up -d --remove-orphans "${services[@]}"
  wait_ready
  reload_gateway
}

deploy_one() {
  local repo=$1 tag=$2
  declare -A compose_service=(
    [auth]=auth [catalogue]=catalogue [order]=order [delivery]=delivery
    [reporting]=reporting [gateway]=kong [front-web]=front-web [front-admin]=front-admin
  )
  local svc=${compose_service[$repo]:-}
  [[ -n $svc ]] || { echo "Service inconnu : $repo" >&2; exit 2; }
  [[ $tag =~ ^[A-Za-z0-9._-]{1,64}$ ]] || { echo "Tag invalide : '$tag'" >&2; exit 2; }

  ensure_env
  local image="$REGISTRY/$repo:$tag"
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    # Jeton GitHub du job (lecture du paquet GHCR), lu sur l'entrée standard, utilisé dans
    # une configuration Docker jetable
    local ghcr_token="" config
    [[ -t 0 ]] || read -r ghcr_token || true
    config=$(mktemp -d)
    if [[ -n $ghcr_token ]]; then
      echo "$ghcr_token" | DOCKER_CONFIG=$config docker login ghcr.io -u github-actions --password-stdin >/dev/null
    fi
    DOCKER_CONFIG=$config docker pull --quiet "$image"
    rm -rf "$config"
  fi

  local var
  var="$(tr 'a-z-' 'A-Z_' <<<"$repo")_TAG"
  sed -i "/^${var}=/d" "$DIR/tags.env"
  echo "${var}=${tag}" >>"$DIR/tags.env"
  echo "==> $repo : $tag"
  # depends_on : démarre aussi les bases et l'Event Bus s'ils ne tournent pas encore
  compose up -d "$svc"
  wait_ready
  [[ $svc == kong ]] || reload_gateway
}

install_config() {
  echo "==> Configuration (dépôt infra)"
  local tmp
  tmp=$(mktemp -d)
  tar -xzf - -C "$tmp"
  [[ -f $tmp/docker-compose.yml && -f $tmp/deploy.sh ]] || { echo "Archive incomplète" >&2; exit 2; }
  install -m 644 "$tmp/docker-compose.yml" "$DIR/docker-compose.yml"
  install -m 755 "$tmp/deploy.sh" "$DIR/deploy.sh"
  rm -rf "$tmp"
}

main() {
  cd "$DIR"
  case "${1:-}" in
    config)
      install_config
      exec "$DIR/deploy.sh" all </dev/null
      ;;
    all) deploy_all ;;
    status) status ;;
    "") sed -n '2,14p' "$0"; exit 2 ;;
    *) deploy_one "$1" "${2:?tag manquant}" ;;
  esac
}

main "$@"
