#!/usr/bin/env bash
# Secret RELEASE_TESTS_TOKEN des tests de release (tests/README.md, « Mise en place ») dans
# chaque dépôt qui déploie, et dans infra (PR qui touchent tests/). Plan GitHub Free : pas de
# secret d'organisation pour les dépôts privés, d'où un secret par dépôt.
#
#   scripts/set-release-tests-token.sh     le jeton est saisi au clavier (masqué)
set -euo pipefail

ORG=${ORG:-GoodFoodTeam2}
REPOS=(infra auth catalogue order delivery reporting gateway front-web front-admin)

read -rsp "Jeton GitHub des tests de release (masqué) : " token
echo
[[ $token =~ ^(ghp_|github_pat_) ]] || { echo "Jeton GitHub attendu (ghp_... ou github_pat_...)" >&2; exit 1; }

# Vérifications : lecture de front-mobile et d'une image GHCR d'un autre dépôt
GH_TOKEN=$token gh api "repos/$ORG/front-mobile" --jq .full_name >/dev/null ||
  { echo "Le jeton ne lit pas $ORG/front-mobile (droit repo)" >&2; exit 1; }
org=$(printf %s "$ORG" | tr "[:upper:]" "[:lower:]")
bearer=$(curl -sf -u "x:$token" "https://ghcr.io/token?scope=repository:$org/auth:pull" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
curl -sf -o /dev/null -H "Authorization: Bearer $bearer" \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json' \
  "https://ghcr.io/v2/$org/auth/manifests/latest" ||
  { echo "Le jeton ne lit pas les images GHCR (droit read:packages)" >&2; exit 1; }

for repo in "${REPOS[@]}"; do
  printf '%s' "$token" | gh secret set RELEASE_TESTS_TOKEN -R "$ORG/$repo"
  echo "  $ORG/$repo"
done
unset token
