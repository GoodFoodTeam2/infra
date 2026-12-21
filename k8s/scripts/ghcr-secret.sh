#!/usr/bin/env bash
# Enregistre dans le cluster le jeton GitHub qui permet de télécharger les images privées
# de ghcr.io/goodfoodteam2 (Secret « ghcr » du namespace goodfood, type imagePullSecret).
#
#   1. GitHub > Settings > Developer settings > Personal access tokens > Tokens (classic)
#      > Generate new token (classic) : droit « read:packages » UNIQUEMENT, expiration
#      après la soutenance. (Les jetons « fine-grained » ne donnent pas accès à GHCR.)
#   2. Copier le jeton, puis lancer : k8s/scripts/ghcr-secret.sh
#
# Le jeton est lu dans le presse-papiers (macOS) ou au clavier, et part vers le nœud par
# l'entrée standard de SSH : jamais dans une ligne de commande, un fichier ou le dépôt.
set -euo pipefail

NAMESPACE=goodfood
SECRET=ghcr
TEST_REPO=goodfoodteam2/catalogue   # dépôt d'image privé servant au test du jeton

if command -v pbpaste >/dev/null && [[ $(pbpaste) =~ ^gh[po]_[A-Za-z0-9]{30,}$ ]]; then
  token=$(pbpaste)
  echo "==> Jeton lu dans le presse-papiers"
else
  read -rsp "Jeton GitHub (read:packages) : " token
  echo
fi
[[ $token =~ ^gh[po]_ ]] || { echo "Ce n'est pas un jeton GitHub (ghp_…)." >&2; exit 1; }

# Vérifie que le jeton ouvre bien les images privées avant de l'enregistrer
code=$(curl -s -o /dev/null -w '%{http_code}' -u "goodfood:$token" \
  "https://ghcr.io/token?service=ghcr.io&scope=repository:$TEST_REPO:pull")
[[ $code == 200 ]] || { echo "GHCR refuse ce jeton (HTTP $code) : droit read:packages ?" >&2; exit 1; }
echo "==> Jeton accepté par ghcr.io"

manifest=$(TOKEN="$token" NS="$NAMESPACE" NAME="$SECRET" python3 -c '
import base64, json, os
auth = base64.b64encode(("goodfood:" + os.environ["TOKEN"]).encode()).decode()
cfg = json.dumps({"auths": {"ghcr.io": {"auth": auth}}})
print(json.dumps({
  "apiVersion": "v1", "kind": "List", "items": [
    {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": os.environ["NS"]}},
    {"apiVersion": "v1", "kind": "Secret", "type": "kubernetes.io/dockerconfigjson",
     "metadata": {"name": os.environ["NAME"], "namespace": os.environ["NS"]},
     "data": {".dockerconfigjson": base64.b64encode(cfg.encode()).decode()}},
  ]}))
')
unset token

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$DIR/cluster.sh" shell "sudo k3s kubectl apply -f -" <<<"$manifest"
echo "==> Secret $NAMESPACE/$SECRET enregistré. Tu peux vider le presse-papiers (copier autre chose)."
