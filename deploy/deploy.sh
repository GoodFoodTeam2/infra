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
#   deploy.sh vault-init        initialise le coffre (une fois, administrateur seulement) ;
#                               sortie standard : clé de récupération
#   deploy.sh secret-set <NOM>  entrée standard : valeur ; enregistrée dans le coffre
#   deploy.sh secrets           affiche les secrets du coffre (administrateur)
#
# Secrets : dans le coffre HashiCorp Vault du serveur (deploy/vault/), jamais ailleurs. À
# chaque déploiement, ils sont lus avec le rôle « deploy » (lecture seule) dans un fichier en
# mémoire (/run, tmpfs), effacé à la fin du script. La clé de déploiement de GitHub ne peut
# lancer ni vault-init, ni secret-set, ni secrets (goodfood-ssh).
# Versions déployées : /opt/goodfood/tags.env (retour arrière : relancer avec l'ancien tag).

set -euo pipefail

DIR=/opt/goodfood
REGISTRY=ghcr.io/goodfoodteam2
# Identifiants AppRole (role_id, secret_id) des rôles deploy et admin : root seulement
VAULT_AUTH=$DIR/vault-auth
VAULT_CONTAINER=goodfood-vault
KV_PATH=goodfood/production
RUN_DIR=/run/goodfood
SECRETS=$RUN_DIR/secrets.env
# Ancien fichier de secrets en clair (avant le coffre) : importé par vault-init, puis effacé
LEGACY_SECRETS=$DIR/secrets.env

# Tout est dans des fonctions : bash lit le fichier en entier avant d'exécuter main, donc
# remplacer ce script pendant « config » est sans effet sur l'exécution en cours.

compose() {
  docker compose --project-directory "$DIR" --env-file "$SECRETS" --env-file "$DIR/runtime.env" \
    --env-file "$DIR/tags.env" "$@"
}

# --- Coffre de secrets ------------------------------------------------------------------

# CLI du coffre, dans son conteneur. Jeton transmis par l'environnement (VAULT_TOKEN), jamais
# dans la ligne de commande. vault_cli n'attache pas l'entrée standard (deploy_one y lit le
# jeton GHCR) ; vault_cli_in la transmet, pour les valeurs envoyées en JSON (argument « - »).
vault_cli() {
  docker exec -e VAULT_TOKEN "$VAULT_CONTAINER" vault "$@"
}

vault_cli_in() {
  docker exec -i -e VAULT_TOKEN "$VAULT_CONTAINER" vault "$@"
}

start_vault() {
  [[ -f $DIR/vault/compose.yml ]] || { echo "$DIR/vault absent : scripts/vault.sh init (ou scripts/server.sh config)" >&2; exit 1; }
  docker compose --project-directory "$DIR/vault" -f "$DIR/vault/compose.yml" \
    --env-file "$DIR/runtime.env" up -d --quiet-pull >/dev/null
  local _ out
  for _ in $(seq 1 30); do
    # Code 2 (scellé) attendu tant que le coffre n'est pas initialisé : on lit le JSON
    out=$(vault_cli status -format=json 2>/dev/null || true)
    if [[ -n $out ]] && jq -e . >/dev/null 2>&1 <<<"$out"; then
      VAULT_STATUS=$out
      return 0
    fi
    sleep 2
  done
  echo "Le coffre (Vault) ne répond pas : docker logs $VAULT_CONTAINER" >&2
  exit 1
}

vault_ready() {
  start_vault
  if [[ $(jq -r .initialized <<<"$VAULT_STATUS") != true ]]; then
    cat >&2 <<EOF
Coffre de secrets non initialisé : aucun déploiement possible (stack inchangée).
Depuis un poste administrateur : scripts/vault.sh init
EOF
    exit 1
  fi
  if [[ $(jq -r .sealed <<<"$VAULT_STATUS") == true ]]; then
    echo "Coffre scellé : descellement KMS impossible (clé alias/goodfood-vault-unseal, identifiants du Learner Lab ?). docker logs $VAULT_CONTAINER" >&2
    exit 1
  fi
}

# Jeton court (15 min, utilisable depuis 127.0.0.1 seulement) pour le rôle deploy ou admin
vault_login() {
  local role=$1 file="$VAULT_AUTH/$1.json"
  [[ -s $file ]] || { echo "Identifiants du rôle $role absents ($file) : scripts/vault.sh init" >&2; exit 1; }
  VAULT_TOKEN=$(vault_cli_in write -format=json auth/approle/login - <"$file" | jq -r .auth.client_token)
  export VAULT_TOKEN
}

vault_logout() {
  vault_cli token revoke -self >/dev/null 2>&1 || true
  unset VAULT_TOKEN
}

# Secrets du coffre dans un fichier en mémoire, au format attendu par docker compose
render_secrets() {
  vault_ready
  install -d -m 700 "$RUN_DIR"
  trap 'rm -f "$SECRETS"' EXIT
  vault_login deploy
  (
    umask 077
    vault_cli kv get -format=json "$KV_PATH" |
      jq -r '.data.data | to_entries[] | "\(.key)=\(.value)"' >"$SECRETS"
  )
  vault_logout
}

generated_secrets_json() {
  local sql
  # Politique SQL Server : majuscule, minuscule, chiffre, caractère spécial
  sql="Gf-$(openssl rand -hex 12)-$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 12)!"
  jq -n --arg jwt "$(openssl rand -hex 32)" --arg sql "$sql" \
    --arg pg "$(openssl rand -hex 16)" --arg bus "$(openssl rand -hex 16)" \
    --arg webhook "$(openssl rand -hex 24)" \
    '{JWT_SIGNING_KEY: $jwt, SQLSERVER_SA_PASSWORD: $sql, CATALOGUE_DB_PASSWORD: $pg,
      EVENT_BUS_PASSWORD: $bus, PAYMENT_WEBHOOK_SECRET: $webhook}'
}

# Ancien secrets.env (NOM=valeur) en objet JSON : les bases existantes gardent leurs mots de passe
legacy_secrets_json() {
  jq -Rn '[inputs | select(test("^[A-Z][A-Z0-9_]*=")) | capture("^(?<k>[^=]+)=(?<v>.*)$")]
    | map({(.k): .v}) | add // {}' <"$LEGACY_SECRETS"
}

vault_init() {
  ensure_runtime
  start_vault
  [[ $(jq -r .initialized <<<"$VAULT_STATUS") != true ]] || { echo "Coffre déjà initialisé." >&2; exit 1; }

  echo "==> Initialisation du coffre (descellement AWS KMS)" >&2
  local init
  init=$(vault_cli operator init -recovery-shares=1 -recovery-threshold=1 -format=json)
  VAULT_TOKEN=$(jq -r .root_token <<<"$init")
  export VAULT_TOKEN

  local _
  for _ in $(seq 1 30); do
    [[ $(vault_cli status -format=json 2>/dev/null | jq -r .sealed) == false ]] && break
    sleep 1
  done

  echo "==> Journal d'audit, moteur KV, politiques, rôles AppRole" >&2
  vault_cli audit enable file file_path=/vault/logs/audit.log >/dev/null
  vault_cli secrets enable -path=goodfood -version=2 kv >/dev/null
  vault_cli_in policy write goodfood-deploy - >/dev/null <<EOF
# Déploiement (deploy.sh, GitHub Actions via SSH) : lecture seule des secrets de production
path "goodfood/data/production" {
  capabilities = ["read"]
}
EOF
  vault_cli_in policy write goodfood-admin - >/dev/null <<EOF
# Administration (scripts/set-secret.sh, scripts/server.sh secrets) : lecture et écriture
path "goodfood/data/production" {
  capabilities = ["create", "read", "update", "patch"]
}
path "goodfood/metadata/production" {
  capabilities = ["read"]
}
EOF
  vault_cli auth enable approle >/dev/null
  install -d -m 700 "$VAULT_AUTH"
  local role
  for role in deploy admin; do
    vault_cli write "auth/approle/role/$role" token_policies="goodfood-$role" \
      token_ttl=15m token_max_ttl=15m token_bound_cidrs=127.0.0.1/32 \
      secret_id_bound_cidrs=127.0.0.1/32 >/dev/null
    (
      umask 077
      jq -n --arg role_id "$(vault_cli read -format=json "auth/approle/role/$role/role-id" | jq -r .data.role_id)" \
        --arg secret_id "$(vault_cli write -format=json -f "auth/approle/role/$role/secret-id" | jq -r .data.secret_id)" \
        '{role_id: $role_id, secret_id: $secret_id}' >"$VAULT_AUTH/$role.json"
    )
  done

  if [[ -s $LEGACY_SECRETS ]]; then
    echo "==> Import de $LEGACY_SECRETS dans le coffre" >&2
    legacy_secrets_json | vault_cli_in kv put "$KV_PATH" - >/dev/null
  else
    echo "==> Génération des secrets (première installation)" >&2
    generated_secrets_json | vault_cli_in kv put "$KV_PATH" - >/dev/null
  fi

  # Plus aucun jeton root : la configuration ne change plus qu'avec la clé de récupération
  # (vault operator generate-root)
  vault_cli token revoke -self >/dev/null
  unset VAULT_TOKEN
  if [[ -f $LEGACY_SECRETS ]]; then
    shred -u "$LEGACY_SECRETS"
    echo "==> $LEGACY_SECRETS effacé" >&2
  fi
  echo "==> Coffre prêt" >&2
  jq '{recovery_key: .recovery_keys_b64[0]}' <<<"$init"
}

secret_set() {
  local name=$1 value
  [[ $name =~ ^[A-Z][A-Z0-9_]*$ ]] || { echo "Nom invalide : $name" >&2; exit 2; }
  IFS= read -r value || true
  [[ -n $value ]] || { echo "Valeur vide (entrée standard)" >&2; exit 2; }
  vault_ready
  vault_login admin
  jq -n --arg k "$name" --arg v "$value" '{($k): $v}' | vault_cli_in kv patch "$KV_PATH" - >/dev/null
  vault_logout
  echo "==> $name enregistré dans le coffre"
}

show_secrets() {
  vault_ready
  vault_login admin
  vault_cli kv get -format=json "$KV_PATH" | jq -r '.data.data | to_entries[] | "\(.key)=\(.value)"'
  vault_logout
}

# --- Stack --------------------------------------------------------------------------------

ensure_runtime() {
  # IP publique (Elastic IP) et région lues dans les métadonnées de l'instance
  local token ip region
  token=$(curl -fsS -X PUT http://169.254.169.254/latest/api/token \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')
  ip=$(curl -fsS -H "X-aws-ec2-metadata-token: $token" \
    http://169.254.169.254/latest/meta-data/public-ipv4)
  region=$(curl -fsS -H "X-aws-ec2-metadata-token: $token" \
    http://169.254.169.254/latest/meta-data/placement/region)
  printf 'REGISTRY=%s\nPUBLIC_HOST=%s\nAWS_REGION=%s\n' "$REGISTRY" "$ip" "$region" >"$DIR/runtime.env"
  touch "$DIR/tags.env"
}

ensure_env() {
  ensure_runtime
  render_secrets
}

# Kong garde en cache l'échec de résolution d'un service absent à son démarrage (« failure to
# get a peer from the ring-balancer ») : rechargement après chaque déploiement.
reload_gateway() {
  if grep -qx goodfood-kong-1 <<<"$(docker ps --format '{{.Names}}')"; then
    docker exec goodfood-kong-1 kong reload >/dev/null 2>&1 && echo "==> Kong rechargé" || true
  fi
}

status() {
  docker ps -a --filter name=^goodfood- \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
}

wait_ready() {
  echo "==> Attente du démarrage"
  local _ pending=""
  for _ in $(seq 1 36); do
    pending=$(docker ps --filter name=^goodfood- \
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
  [[ -f $tmp/docker-compose.yml && -f $tmp/deploy.sh && -f $tmp/vault/compose.yml && -f $tmp/vault/vault.hcl ]] || { echo "Archive incomplète" >&2; exit 2; }
  install -m 644 "$tmp/docker-compose.yml" "$DIR/docker-compose.yml"
  install -m 755 "$tmp/deploy.sh" "$DIR/deploy.sh"
  install -d -m 755 "$DIR/vault"
  install -m 644 "$tmp/vault/compose.yml" "$DIR/vault/compose.yml"
  install -m 644 "$tmp/vault/vault.hcl" "$DIR/vault/vault.hcl"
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
    vault-init) vault_init ;;
    secret-set) secret_set "${2:?nom du secret}" ;;
    secrets) show_secrets ;;
    "") sed -n '2,24p' "$0"; exit 2 ;;
    *) deploy_one "$1" "${2:?tag manquant}" ;;
  esac
}

main "$@"
