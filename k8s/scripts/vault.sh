#!/usr/bin/env bash
# Coffre de secrets de production (HashiCorp Vault sur k3s, SCRUM-166).
#
#   k8s/scripts/vault.sh install       Vault + External Secrets Operator (k8s/manifests/vault)
#   k8s/scripts/vault.sh init          une fois : initialise le coffre, y importe goodfood-secrets
#                                      (mêmes valeurs), puis goodfood-secrets est recopié du coffre
#   k8s/scripts/vault.sh status        état du coffre et de la synchronisation
#   k8s/scripts/vault.sh secrets       clés du coffre et versions (valeurs masquées)
#   k8s/scripts/vault.sh set <CLÉ>     ajoute ou modifie un secret (saisi au clavier, masqué),
#                                      puis redémarre les services qui l'utilisent
#   k8s/scripts/vault.sh audit [n]     dernières opérations du journal d'audit
#   k8s/scripts/vault.sh backup        instantané chiffré du coffre dans ~/.goodfood/
#
# Prérequis : terraform -chdir=k8s/terraform apply (clé KMS de descellement).
# Le jeton admin et les clés de récupération sont dans ~/.goodfood/vault.json (droits 600) sur
# le poste admin, nulle part ailleurs. Le jeton expire après 32 jours sans usage : chaque
# commande le renouvelle.
set -euo pipefail
export COPYFILE_DISABLE=1

K8S="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER="$K8S/scripts/cluster.sh"
STATE_DIR="${GOODFOOD_STATE_DIR:-$HOME/.goodfood}"
STATE="$STATE_DIR/vault.json"

# node <commande> [args] : exécute k8s/node/vault-admin.sh en root sur le nœud. Le script
# passe encodé dans la commande (il ne contient aucun secret) : l'entrée standard reste libre
# pour les jetons et les valeurs.
node() {
  local script
  script=$(base64 <"$K8S/node/vault-admin.sh" | tr -d '\n')
  "$CLUSTER" shell "sudo bash -c \"\$(echo $script | base64 -d)\" vault-admin $*"
}

admin_token() {
  [[ -f $STATE ]] || { echo "$STATE introuvable : coffre initialisé depuis un autre poste ?" >&2; exit 1; }
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["admin_token"])' "$STATE"
}

case "${1:-}" in
  install)
    echo "==> Vault et External Secrets Operator (k8s/manifests/vault)"
    tar --no-xattrs -czf - -C "$K8S/manifests/vault" . | "$CLUSTER" shell "set -e
      tmp=\$(mktemp -d); tar -xzf - -C \$tmp
      sudo k3s kubectl apply -k \$tmp; rm -rf \$tmp
      echo '==> Attente d External Secrets (CRD et webhook)'
      for _ in \$(seq 60); do
        sudo k3s kubectl get crd externalsecrets.external-secrets.io >/dev/null 2>&1 &&
          sudo k3s kubectl -n external-secrets rollout status deploy/external-secrets-webhook --timeout=10s >/dev/null 2>&1 && break
        sleep 5
      done
      sudo k3s kubectl -n external-secrets get pods
      sudo k3s kubectl -n vault get pods"
    echo "==> Ensuite : $0 init (une fois) ; « Running 0/1 » est normal tant que le coffre n'est pas initialisé"
    ;;
  init)
    [[ -e $STATE || -e $STATE.init ]] && { echo "$STATE(.init) existe déjà : coffre déjà initialisé ?" >&2; exit 1; }
    mkdir -p "$STATE_DIR"
    chmod 700 "$STATE_DIR"
    umask 077
    raw="$STATE.init"
    # Écrit au fil de l'eau : les clés de récupération sont gardées même si init échoue ensuite
    node init </dev/null >"$raw" || { echo "Échec de l'initialisation : $raw conservé (clés de récupération)" >&2; exit 1; }
    python3 - "$raw" "$STATE" <<'PY' || { echo "Réponse illisible : $raw conservé" >&2; exit 1; }
import json, sys
state = {}
for line in open(sys.argv[1]):
    if line.strip():
        state.update(json.loads(line))
state.pop("root_token", None)  # révoqué à la fin de l'initialisation
assert state["admin_token"] and len(state["recovery_keys_b64"]) == 3
with open(sys.argv[2], "w") as f:
    json.dump(state, f, indent=2)
PY
    rm -f "$raw"
    echo "==> Jeton admin et clés de récupération enregistrés dans $STATE (à sauvegarder hors du Mac)"
    node switch <"$K8S/manifests/goodfood/secrets.yaml"
    echo "==> Coffre en place. Fusionner ensuite la PR (la CI applique le même secrets.yaml)."
    ;;
  status)
    node status </dev/null
    ;;
  secrets)
    admin_token | node secrets
    ;;
  set)
    key="${2:?usage: $0 set <CLÉ>}"
    if [[ -t 0 ]]; then
      read -rsp "Valeur de $key (masquée) : " value
      echo
    else
      value=$(cat)
    fi
    [[ -n $value ]] || { echo "Valeur vide" >&2; exit 1; }
    { admin_token; printf '%s' "$value"; } | node set "$key"
    unset value
    ;;
  audit)
    admin_token | node audit "${2:-20}"
    ;;
  backup)
    umask 077
    out="$STATE_DIR/vault-$(date +%Y%m%d-%H%M%S).snap"
    admin_token | node backup >"$out"
    echo "==> $out ($(wc -c <"$out" | tr -d ' ') octets, chiffré : restauration avec la même clé KMS)"
    ;;
  *)
    sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
