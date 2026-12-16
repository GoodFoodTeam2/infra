#!/usr/bin/env bash
# Accès local aux outils internes du serveur, par tunnel SSH (aucun port ouvert sur Internet).
#
#   scripts/tunnel.sh mailpit    http://localhost:8025   e-mails (réinitialisation de mot de passe)
#   scripts/tunnel.sh rabbitmq   http://localhost:15672  Event Bus (goodfood / EVENT_BUS_PASSWORD)
#   scripts/tunnel.sh mongo      mongodb://localhost:27017/?directConnection=true
#   scripts/tunnel.sh postgres   localhost:5432 (catalogue / CATALOGUE_DB_PASSWORD)
#
# Mots de passe : scripts/server.sh secrets
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

case "${1:-}" in
  mailpit) port=8025 ;;
  rabbitmq) port=15672 ;;
  mongo) port=27017 ;;
  postgres) port=5432 ;;
  *) sed -n '2,9p' "$0"; exit 2 ;;
esac

echo "Tunnel ouvert sur localhost:$port (Ctrl+C pour fermer)"
admin_ssh -N -L "$port:127.0.0.1:$port"
