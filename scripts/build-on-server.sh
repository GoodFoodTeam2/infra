#!/usr/bin/env bash
# Construit une image directement sur le serveur (x86_64), à partir d'une copie locale d'un
# dépôt, puis la déploie. Utile avant que le déploiement continu soit en place (premier
# démarrage) ou pour tester une branche. Le code est envoyé par SSH (git archive), le
# serveur n'a pas besoin d'accès GitHub.
#
#   scripts/build-on-server.sh <dépôt local> <service> [ref git] [target]
#   ex. : scripts/build-on-server.sh ../catalogue catalogue origin/develop production
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

repo=${1:?dépôt local}
service=${2:?service (auth, catalogue, order, delivery, reporting, gateway, front-web, front-admin)}
ref=${3:-HEAD}
target=${4:-}

sha=$(git -C "$repo" rev-parse --short=12 "$ref")
tag="srv-$sha"
image="ghcr.io/goodfoodteam2/$service:$tag"
echo "==> $service @ $ref ($sha) -> $image"

target_opt=""
[[ -n $target ]] && target_opt="--target $target"

# Seuls les fichiers suivis par git sont envoyés (ni node_modules ni secrets locaux)
git -C "$repo" archive --format=tar "$ref" |
  admin_ssh "set -e; ctx=\$(mktemp -d); trap 'rm -rf \$ctx' EXIT; tar -xf - -C \$ctx;
    docker build --quiet $target_opt -t $image \$ctx; sudo /opt/goodfood/deploy.sh $service $tag </dev/null"
