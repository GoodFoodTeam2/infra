#!/usr/bin/env bash
# Déploiement sur le cluster k3s GoodFood (root). Même interface que deploy/deploy.sh du
# serveur Docker Compose : les workflows GitHub (deploy-service.yml) ne changent pas.
#
#   k8s-deploy.sh <service> <tag>   une image : auth, catalogue, order, delivery, reporting,
#                                   gateway, front-web, front-admin. Si les nouveaux pods ne
#                                   démarrent pas, retour automatique à la version précédente.
#   k8s-deploy.sh config            entrée standard : archive .tar.gz de k8s/manifests/goodfood
#                                   (dépôt infra), appliquée en gardant les versions déployées
#   k8s-deploy.sh status            état des pods
#   k8s-deploy.sh init-tags         relève les versions en cours (installation)
#
# Versions déployées : /opt/goodfood/k8s/tags.env (service=commit). Les manifestes reçus vont
# dans base/ ; overlay/ les applique avec ces versions, donc un « config » ne fait jamais
# revenir une image à une version plus ancienne.
set -euo pipefail

DIR=/opt/goodfood/k8s
REGISTRY=ghcr.io/goodfoodteam2
KUBECTL=(/usr/local/bin/k3s kubectl -n goodfood)

# Image (dépôt) -> Deployment / conteneur
declare -A DEPLOYMENT=(
  [auth]=auth [catalogue]=catalogue [order]=order [delivery]=delivery
  [reporting]=reporting [gateway]=kong [front-web]=front-web [front-admin]=front-admin
)

write_overlay() {
  mkdir -p "$DIR/overlay"
  {
    echo "# Généré par k8s-deploy.sh : versions de $DIR/tags.env"
    echo "apiVersion: kustomize.config.k8s.io/v1beta1"
    echo "kind: Kustomization"
    echo "resources: [../base]"
    echo "images:"
    local svc tag
    while IFS='=' read -r svc tag; do
      [[ -n $svc && -n $tag ]] && printf '  - name: %s/%s\n    newTag: %s\n' "$REGISTRY" "$svc" "$tag"
    done <"$DIR/tags.env"
  } >"$DIR/overlay/kustomization.yaml"
}

set_tag() {
  touch "$DIR/tags.env"
  sed -i "/^$1=/d" "$DIR/tags.env"
  echo "$1=$2" >>"$DIR/tags.env"
}

status() {
  "${KUBECTL[@]}" get pods -o wide
}

init_tags() {
  local svc image
  for svc in "${!DEPLOYMENT[@]}"; do
    image=$("${KUBECTL[@]}" get deploy "${DEPLOYMENT[$svc]}" \
      -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)
    [[ $image == "$REGISTRY/$svc:"* ]] && set_tag "$svc" "${image##*:}"
  done
  sort -o "$DIR/tags.env" "$DIR/tags.env"
  cat "$DIR/tags.env"
}

deploy_one() {
  local svc=$1 tag=$2
  local dep=${DEPLOYMENT[$svc]:-}
  [[ -n $dep ]] || { echo "Service inconnu : $svc" >&2; exit 2; }
  [[ $tag =~ ^[A-Za-z0-9._-]{1,64}$ ]] || { echo "Tag invalide : '$tag'" >&2; exit 2; }
  # Le workflow envoie son jeton GHCR sur l'entrée standard (utile au serveur Compose) :
  # ignoré ici, le cluster a son propre Secret « ghcr »
  [[ -t 0 ]] || cat >/dev/null

  echo "==> $svc : $tag"
  "${KUBECTL[@]}" set image "deploy/$dep" "$dep=$REGISTRY/$svc:$tag"
  if ! "${KUBECTL[@]}" rollout status "deploy/$dep" --timeout=300s; then
    echo "::error::$svc:$tag ne démarre pas : retour à la version précédente" >&2
    "${KUBECTL[@]}" get pods -l "app=$dep" >&2 || true
    # Événements récents de ces pods (image introuvable, plantage au démarrage...)
    "${KUBECTL[@]}" get events --sort-by=.lastTimestamp \
      -o custom-columns=OBJET:.involvedObject.name,RAISON:.reason,MESSAGE:.message |
      grep -E "^$dep-" | tail -10 >&2 || true
    "${KUBECTL[@]}" rollout undo "deploy/$dep"
    "${KUBECTL[@]}" rollout status "deploy/$dep" --timeout=180s || true
    exit 1
  fi
  set_tag "$svc" "$tag"
  write_overlay
  echo "==> Déploiement terminé"
}

install_config() {
  echo "==> Configuration (dépôt infra, k8s/manifests/goodfood)"
  local tmp
  tmp=$(mktemp -d)
  tar -xzf - -C "$tmp"
  [[ -f $tmp/kustomization.yaml ]] || { echo "Archive incomplète (kustomization.yaml)" >&2; exit 2; }
  touch "$DIR/tags.env"
  # Vérifie le rendu avant de remplacer quoi que ce soit
  rm -rf "$DIR/base.new" && mv "$tmp" "$DIR/base.new"
  /usr/local/bin/k3s kubectl kustomize "$DIR/base.new" >/dev/null
  rm -rf "$DIR/base" && mv "$DIR/base.new" "$DIR/base"
  write_overlay
  "${KUBECTL[@]}" apply -k "$DIR/overlay"
  local dep
  for dep in $("${KUBECTL[@]}" get deploy -o name) $("${KUBECTL[@]}" get statefulset -o name); do
    "${KUBECTL[@]}" rollout status "$dep" --timeout=300s
  done
  status
  echo "==> Configuration appliquée"
}

main() {
  mkdir -p "$DIR"
  case "${1:-}" in
    config) install_config ;;
    status) status ;;
    init-tags) init_tags ;;
    "") sed -n '2,17p' "$0"; exit 2 ;;
    *) deploy_one "$1" "${2:?tag manquant}" ;;
  esac
}

main "$@"
