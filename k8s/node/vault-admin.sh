#!/usr/bin/env bash
# Administration du coffre Vault, exécutée en root sur le nœud k3s. Envoyée à chaque appel
# par k8s/scripts/vault.sh (poste admin), jamais installée sur le nœud.
#
# Jetons et valeurs arrivent sur l'entrée standard (première ligne : jeton) et vont au pod
# Vault de la même façon : jamais dans une ligne de commande (visible dans ps), un fichier
# ou la sortie. Seuls « init » (clés de récupération puis jeton admin, enregistrés par
# vault.sh sur le poste admin) et « backup » écrivent sur la sortie standard ; tous les
# messages vont sur stderr.
set -euo pipefail

K=(/usr/local/bin/k3s kubectl)
ES_WAIT=90 # secondes, synchronisation External Secrets

log() { echo "==> $*" >&2; }
die() { echo "Erreur : $*" >&2; exit 1; }

# vault_cli <jeton> <arguments vault...> : le reste de l'entrée standard passe à Vault
vault_cli() {
  local token=$1
  shift
  { printf '%s\n' "$token"; cat; } |
    "${K[@]}" -n vault exec -i vault-0 -- sh -c \
      'IFS= read -r VAULT_TOKEN; export VAULT_TOKEN; exec vault "$@"' vault "$@"
}

# Sans jeton ni entrée (status)
vault_plain() { "${K[@]}" -n vault exec vault-0 -- vault "$@"; }

json_field() { python3 -c 'import json,sys; print(json.load(sys.stdin)'"$1"')'; }

initialized() {
  [[ $(vault_plain status -format=json 2>/dev/null | json_field '["initialized"]') == True ]]
}

# Données du Secret goodfood-secrets en JSON {"CLÉ": "valeur"} (stdout, jamais affiché)
k8s_secret_json() {
  "${K[@]}" -n goodfood get secret goodfood-secrets -o json | python3 -c '
import base64, json, sys
data = json.load(sys.stdin).get("data") or {}
print(json.dumps({k: base64.b64decode(v).decode() for k, v in data.items()}, sort_keys=True))'
}

# Empreinte des données (comparaison sans afficher les valeurs)
digest() { python3 -c 'import hashlib,json,sys; print(hashlib.sha256(json.dumps(json.load(sys.stdin),sort_keys=True).encode()).hexdigest())'; }

cmd_init() {
  "${K[@]}" -n vault rollout status statefulset/vault --timeout=120s >/dev/null 2>&1 || true
  initialized && die "coffre déjà initialisé"
  "${K[@]}" -n goodfood get secret goodfood-secrets >/dev/null ||
    die "Secret goodfood/goodfood-secrets introuvable (rien à importer)"

  log "Initialisation (descellement AWS KMS, 3 clés de récupération, 2 nécessaires)"
  local init root
  init=$(vault_plain operator init -recovery-shares=3 -recovery-threshold=2 -format=json)
  root=$(json_field '["root_token"]' <<<"$init")
  # 1re ligne de sortie, tout de suite : les clés de récupération ne sont jamais perdues,
  # même si une étape suivante échoue (vault.sh l'écrit au fil de l'eau)
  python3 -c '
import json, sys
init = json.load(sys.stdin)
print(json.dumps({"recovery_keys_b64": init["recovery_keys_b64"],
                  "recovery_threshold": init["recovery_keys_threshold"],
                  "root_token": init["root_token"]}), flush=True)' <<<"$init"
  for _ in $(seq 30); do
    [[ $(vault_plain status -format=json 2>/dev/null | json_field '["sealed"]') == False ]] && break
    sleep 2
  done

  log "Journal d'audit, moteur KV v2 (secret/), politiques"
  vault_cli "$root" audit enable file file_path=/vault/audit/audit.log </dev/null >&2
  vault_cli "$root" secrets enable -path=secret kv-v2 </dev/null >&2
  vault_cli "$root" policy write goodfood-read - >&2 <<'HCL'
# External Secrets (namespace goodfood) : lecture seule des secrets de l'application
path "secret/data/goodfood" { capabilities = ["read"] }
HCL
  vault_cli "$root" policy write admin - >&2 <<'HCL'
# Poste admin (k8s/scripts/vault.sh) : secrets, politiques, journal d'audit, sauvegardes
path "secret/*"                  { capabilities = ["create", "read", "update", "patch", "delete", "list"] }
path "sys/policies/acl/*"        { capabilities = ["create", "read", "update", "delete", "list"] }
path "sys/audit"                 { capabilities = ["read", "sudo"] }
path "sys/storage/raft/snapshot" { capabilities = ["read"] }
path "auth/kubernetes/role/*"    { capabilities = ["create", "read", "update", "delete", "list"] }
HCL

  log "Authentification kubernetes : rôle goodfood-read (compte de service goodfood-secrets-reader)"
  vault_cli "$root" auth enable kubernetes </dev/null >&2
  vault_cli "$root" write auth/kubernetes/config \
    kubernetes_host=https://kubernetes.default.svc:443 </dev/null >&2
  vault_cli "$root" write auth/kubernetes/role/goodfood-read \
    bound_service_account_names=goodfood-secrets-reader \
    bound_service_account_namespaces=goodfood \
    audience=vault policies=goodfood-read token_ttl=15m token_max_ttl=15m </dev/null >&2

  log "Import des secrets actuels (goodfood/goodfood-secrets, mêmes valeurs)"
  local source_digest vault_digest
  source_digest=$(k8s_secret_json | digest)
  k8s_secret_json | vault_cli "$root" kv put -mount=secret goodfood - >/dev/null
  vault_digest=$(vault_cli "$root" kv get -mount=secret -format=json goodfood </dev/null |
    python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["data"]["data"]))' | digest)
  [[ $source_digest == "$vault_digest" ]] || die "les secrets relus dans le coffre diffèrent"
  log "$(k8s_secret_json | json_field '.__len__()') secrets importés, relus à l'identique"

  log "Jeton admin (renouvelable, 32 jours sans usage) puis révocation du jeton root"
  local admin
  admin=$(vault_cli "$root" token create -policy=admin -period=768h -orphan \
    -display-name=admin -format=json </dev/null | json_field '["auth"]["client_token"]')
  vault_cli "$root" token revoke -self </dev/null >&2

  # 2e ligne de sortie : le jeton admin (le jeton root de la 1re ligne est révoqué)
  printf '{"admin_token": "%s"}\n' "$admin"
}

# Bascule de goodfood-secrets sous External Secrets (manifeste secrets.yaml sur stdin)
cmd_switch() {
  local manifest before backup
  manifest=$(cat)
  before=$(k8s_secret_json | digest)
  backup=$("${K[@]}" -n goodfood get secret goodfood-secrets -o json | python3 -c '
import json, sys
s = json.load(sys.stdin)
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "type": s.get("type", "Opaque"),
                  "metadata": {"name": "goodfood-secrets", "namespace": "goodfood"},
                  "data": s.get("data", {})}))')

  log "External Secrets : SecretStore et ExternalSecret goodfood-secrets"
  "${K[@]}" -n goodfood apply -f - <<<"$manifest" >&2
  if ! wait_synced; then
    # Secret créé hors External Secrets : il le refuse, il est recréé depuis le coffre
    log "Secret existant non géré par External Secrets : recréation depuis le coffre"
    "${K[@]}" -n goodfood delete secret goodfood-secrets >&2
    "${K[@]}" -n goodfood annotate externalsecret goodfood-secrets \
      force-sync="$(date +%s)" --overwrite >/dev/null
    if ! wait_synced; then
      "${K[@]}" -n goodfood delete externalsecret goodfood-secrets >&2 || true
      "${K[@]}" -n goodfood apply -f - <<<"$backup" >&2
      "${K[@]}" -n goodfood describe externalsecret goodfood-secrets >&2 || true
      die "synchronisation impossible : ancien Secret restauré, rien n'a changé pour les pods"
    fi
  fi
  [[ $(k8s_secret_json | digest) == "$before" ]] ||
    { "${K[@]}" -n goodfood apply -f - <<<"$backup" >&2; die "valeurs différentes : ancien Secret restauré"; }
  log "goodfood-secrets recopié du coffre, valeurs identiques (les pods ne redémarrent pas)"
}

wait_synced() {
  local owner
  for _ in $(seq $((ES_WAIT / 3))); do
    owner=$("${K[@]}" -n goodfood get secret goodfood-secrets \
      -o jsonpath='{.metadata.ownerReferences[0].kind}' 2>/dev/null || true)
    if [[ $owner == ExternalSecret ]] && [[ $("${K[@]}" -n goodfood get externalsecret goodfood-secrets \
      -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}') == True ]]; then
      return 0
    fi
    sleep 3
  done
  return 1
}

cmd_status() {
  vault_plain status >&2 || true
  echo >&2
  "${K[@]}" -n goodfood get secretstore,externalsecret >&2 2>/dev/null ||
    log "External Secrets pas encore en place dans goodfood"
}

# Commandes admin : jeton sur la 1re ligne de stdin (renouvelé à chaque usage)
read_admin_token() {
  IFS= read -r ADMIN_TOKEN || die "jeton admin manquant"
  vault_cli "$ADMIN_TOKEN" token renew >/dev/null </dev/null || die "jeton admin refusé ou expiré"
}

cmd_secrets() {
  read_admin_token
  vault_cli "$ADMIN_TOKEN" kv metadata get -mount=secret goodfood </dev/null >&2
  echo >&2
  vault_cli "$ADMIN_TOKEN" kv get -mount=secret -format=json goodfood </dev/null | python3 -c '
import json, sys
data = json.load(sys.stdin)["data"]["data"]
print("Clés de secret/goodfood (valeurs masquées) :")
for key in sorted(data): print(f"  {key:<24} {len(data[key])} caractères")' >&2
}

cmd_set() {
  local key=$1 before
  [[ $key =~ ^[A-Z][A-Z0-9_]{1,63}$ ]] || die "nom de clé invalide : $key"
  read_admin_token
  before=$("${K[@]}" -n goodfood get secret goodfood-secrets -o jsonpath='{.metadata.resourceVersion}')
  # Reste de stdin : la valeur (sans retour à la ligne final)
  vault_cli "$ADMIN_TOKEN" kv patch -mount=secret goodfood "$key=-" >/dev/null
  log "$key enregistré dans le coffre"

  "${K[@]}" -n goodfood annotate externalsecret goodfood-secrets force-sync="$(date +%s)" --overwrite >/dev/null
  for _ in $(seq $((ES_WAIT / 3))); do
    [[ $("${K[@]}" -n goodfood get secret goodfood-secrets -o jsonpath='{.metadata.resourceVersion}') != "$before" ]] && break
    sleep 3
  done
  log "goodfood-secrets synchronisé"

  # Les services lisent leurs secrets au démarrage : redémarrage de ceux qui utilisent la clé
  local workload
  for workload in $("${K[@]}" -n goodfood get deploy,statefulset -o json | KEY="$key" python3 -c '
import json, os, sys
for item in json.load(sys.stdin)["items"]:
    if "\"key\": \"" + os.environ["KEY"] + "\"" in json.dumps(item["spec"]["template"]):
        print(item["kind"].lower() + "/" + item["metadata"]["name"])'); do
    log "Redémarrage de $workload"
    "${K[@]}" -n goodfood rollout restart "$workload" >&2
    "${K[@]}" -n goodfood rollout status "$workload" --timeout=300s >&2
  done
}

cmd_audit() {
  read_admin_token
  # Les valeurs n'y figurent jamais en clair (HMAC)
  "${K[@]}" -n vault exec vault-0 -- tail -n "${1:-20}" /vault/audit/audit.log | python3 -c '
import json, sys
for line in sys.stdin:
    e = json.loads(line)
    if e.get("type") != "response": continue
    a, r = e.get("auth") or {}, e.get("request") or {}
    print(e["time"][:19], a.get("display_name", "-"), r.get("operation"), r.get("path"))' >&2
}

cmd_backup() {
  read_admin_token
  # Instantané chiffré (restauration : même clé KMS) sur stdout, enregistré par vault.sh
  vault_cli "$ADMIN_TOKEN" operator raft snapshot save /tmp/vault.snap </dev/null >&2
  "${K[@]}" -n vault exec vault-0 -- sh -c 'cat /tmp/vault.snap; rm -f /tmp/vault.snap'
}

case "${1:-}" in
  init) cmd_init ;;
  switch) cmd_switch ;;
  status) cmd_status ;;
  secrets) cmd_secrets ;;
  set) cmd_set "${2:?clé manquante}" ;;
  audit) cmd_audit "${2:-20}" ;;
  backup) cmd_backup ;;
  *) die "commande inconnue : ${1:-}" ;;
esac
