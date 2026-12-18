#!/usr/bin/env bash
# Données de démonstration sur le serveur : lance le seed de front-admin (scripts/seed-stack.mjs :
# carte des 10 restaurants, fournisseurs et stocks, promotions, comptes, un mois d'historique)
# contre la stack de production, sans modifier les dépôts des services.
#
#   scripts/seed-on-server.sh <dossier des clones> [options de seed-stack.mjs, ex. --days 31]
#   ex. : scripts/seed-on-server.sh ../repos
#
# Le dossier doit contenir des clones à jour de front-admin, catalogue et order. Rejouable.
#
# Sur le serveur, pendant le seed :
# - les seeds de catalogue et order (ts-node, refusés si NODE_ENV=production) tournent dans des
#   conteneurs jetables construits sur l'étape « development » des Dockerfile, avec la
#   configuration des services en ligne ;
# - order passe sur le prestataire de paiement simulé (l'historique simule les webhooks), puis
#   revient sur Stripe à la fin, même en cas d'erreur ;
# - un faux « docker » traduit les appels « docker compose exec/cp » du seed (pensé pour la stack
#   locale) vers les conteneurs du serveur (une seule base MongoDB, noms goodfood-*-1).
# Secrets : lus dans le coffre du serveur (deploy.sh secrets), dans un fichier temporaire
# root seulement, effacé à la fin ; jamais transmis.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

repos=${1:?dossier contenant les clones front-admin, catalogue et order}
shift
seed_args=("$@")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for spec in front-admin:origin/develop catalogue:origin/main order:origin/main; do
  repo=${spec%%:*} ref=${spec#*:}
  git -C "$repos/$repo" fetch -q origin
  echo "==> $repo @ $ref ($(git -C "$repos/$repo" rev-parse --short=12 "$ref"))"
  mkdir -p "$work/$repo"
  git -C "$repos/$repo" archive "$ref" | tar -xf - -C "$work/$repo"
done

# Faux docker : « docker compose --env-file … -f … <exec|cp> … » → conteneurs du serveur
cat >"$work/docker-shim" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
DOCKER=/usr/bin/docker
[[ ${1:-} == compose ]] || exec $DOCKER "$@"
shift
while [[ $# -gt 0 && $1 == -* ]]; do shift 2; done   # --env-file X -f Y
container() {
  case $1 in
    order-db | delivery-db | reporting-db | mongo) echo goodfood-mongo-1 ;;
    *) echo "goodfood-$1-1" ;;
  esac
}
case $1 in
  exec)
    shift
    [[ $1 == -T ]] && shift
    svc=$1
    shift
    case $svc in
      catalogue | order)
        # Seed du dépôt : conteneur jetable (étape development), configuration du service en ligne
        env=$(mktemp)
        $DOCKER inspect "goodfood-$svc-1" --format '{{range .Config.Env}}{{println .}}{{end}}' |
          grep -vE '^(PATH|NODE_ENV|NODE_VERSION|YARN_VERSION)=' >"$env"
        echo NODE_ENV=development >>"$env"
        rc=0
        $DOCKER run --rm -i --network goodfood_default --env-file "$env" "goodfood-seed/$svc" "$@" || rc=$?
        rm -f "$env"
        exit $rc
        ;;
      *) exec $DOCKER exec -i "$(container "$svc")" "$@" ;;
    esac
    ;;
  cp)
    shift
    src=$1 dst=$2
    exec $DOCKER cp "$src" "$(container "${dst%%:*}"):${dst#*:}"
    ;;
  *) echo "docker compose $1 : non géré par le faux docker du seed" >&2; exit 2 ;;
esac
SHIM

cat >"$work/run.sh" <<'RUN'
#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "$here"

command -v node >/dev/null || { echo "==> Installation de Node.js 22"; dnf install -y -q nodejs22 >/dev/null; }
command -v node >/dev/null || ln -sf "$(command -v node-22)" /usr/local/bin/node

echo "==> Images de seed (étape development)"
docker build -q --target development -t goodfood-seed/catalogue catalogue >/dev/null
docker build -q --target development -t goodfood-seed/order order >/dev/null

# Configuration attendue par le seed (front-admin/infra/.env), tirée du coffre du serveur
(umask 077; /opt/goodfood/deploy.sh secrets >"$here/secrets.env")
set -a
# shellcheck disable=SC1091
. "$here/secrets.env"
set +a
mkdir -p front-admin/infra
umask 077
printf 'SQLSERVER_SA_PASSWORD=%s\nJWT_SIGNING_KEY=%s\nKONG_EXPOSED_PORT=8000\n' \
  "$SQLSERVER_SA_PASSWORD" "$JWT_SIGNING_KEY" >front-admin/infra/.env
touch front-admin/infra/docker-compose.yml
umask 022

compose() {
  docker compose --project-directory /opt/goodfood --env-file "$here/secrets.env" \
    --env-file /opt/goodfood/runtime.env --env-file /opt/goodfood/tags.env "$@"
}
restore() {
  echo "==> order : retour sur Stripe"
  compose up -d order >/dev/null 2>&1
  sleep 10
  docker exec goodfood-kong-1 kong reload >/dev/null 2>&1 || true
}
trap restore EXIT

echo "==> order : prestataire de paiement simulé le temps du seed"
cat >order-fake.yml <<'YML'
services:
  order:
    environment:
      NODE_ENV: development
      PAYMENT_PROVIDER: fake
      PAYMENT_WEBHOOK_SECRET: dev-webhook-secret
YML
compose -f /opt/goodfood/docker-compose.yml -f order-fake.yml up -d order >/dev/null
for _ in $(seq 1 30); do
  [[ $(curl -s -o /dev/null -w '%{http_code}' http://localhost:8000/order/v1/health) == 200 ]] && break
  sleep 3
done
docker exec goodfood-kong-1 kong reload >/dev/null 2>&1 || true

mkdir -p shim
install -m 755 docker-shim shim/docker
cd front-admin
PATH="$here/shim:$PATH" node scripts/seed-stack.mjs "$@"
RUN

echo "==> Seed sur le serveur (plusieurs minutes)"
tar -czf - -C "$work" . |
  admin_ssh "set -e; d=\$(mktemp -d); trap 'sudo rm -rf \$d' EXIT; tar -xzf - -C \$d; sudo bash \$d/run.sh ${seed_args[*]:-}"
echo "==> État des services"
admin_ssh "sudo /opt/goodfood/deploy.sh status"
