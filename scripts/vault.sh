#!/usr/bin/env bash
# Coffre de secrets (HashiCorp Vault) du serveur de production.
#
#   scripts/vault.sh init     une fois : installe deploy/ sur le serveur, initialise le coffre
#                             (descellement AWS KMS), importe /opt/goodfood/secrets.env (puis
#                             l'efface) ou génère les secrets, et redéploie la stack. La clé de
#                             récupération est enregistrée sur ce poste, jamais sur le serveur.
#   scripts/vault.sh status   état du coffre (initialisé, descellé, type de descellement)
#   scripts/vault.sh audit    derniers accès au coffre (valeurs masquées par Vault : HMAC)
#
# Lire et écrire les secrets : scripts/server.sh secrets, scripts/set-secret.sh.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

RECOVERY_FILE=${VAULT_RECOVERY_FILE:-$HOME/.goodfood/vault-recovery-key.json}

case "${1:-}" in
  init)
    [[ ! -e $RECOVERY_FILE ]] || { echo "$RECOVERY_FILE existe déjà : coffre déjà initialisé ?" >&2; exit 1; }
    echo "==> Installation de deploy/ sur le serveur"
    # Copie directe (pas « deploy.sh config ») : le deploy.sh en place peut être antérieur au coffre
    tar -czf - -C "$ROOT/deploy" docker-compose.yml deploy.sh vault |
      admin_ssh "sudo sh -c 'set -e; t=\$(mktemp -d); tar -xzf - -C \$t; \
        install -m 755 \$t/deploy.sh /opt/goodfood/deploy.sh; \
        install -m 644 \$t/docker-compose.yml /opt/goodfood/docker-compose.yml; \
        install -d -m 755 /opt/goodfood/vault; \
        install -m 644 \$t/vault/compose.yml \$t/vault/vault.hcl /opt/goodfood/vault/; rm -rf \$t'"
    install -d -m 700 "$(dirname "$RECOVERY_FILE")"
    recovery=$(admin_ssh "sudo /opt/goodfood/deploy.sh vault-init")
    (umask 077; printf '%s\n' "$recovery" >"$RECOVERY_FILE")
    cat <<MSG
==> Clé de récupération enregistrée dans $RECOVERY_FILE
    Range-la dans un gestionnaire de mots de passe de l'équipe, puis efface ce fichier.
    Elle ne sert pas au descellement (KMS), seulement à regénérer un jeton root
    (vault operator generate-root) pour changer la configuration du coffre.
MSG
    echo "==> Redéploiement de la stack avec les secrets du coffre"
    admin_ssh "sudo /opt/goodfood/deploy.sh all" | tail -3
    ;;
  status)
    admin_ssh "docker exec goodfood-vault vault status" || true
    ;;
  audit)
    admin_ssh "sudo docker exec goodfood-vault tail -n ${2:-20} /vault/logs/audit.log" |
      jq -c 'select(.type == "response") | {time, path: .request.path, operation: .request.operation,
        role: .auth.metadata.role_name, policies: .auth.policies, error}'
    ;;
  *)
    sed -n '2,11p' "$0"
    exit 2
    ;;
esac
