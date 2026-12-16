#!/usr/bin/env bash
# Génère (une fois) les deux clés SSH du serveur :
#   ~/.ssh/goodfood_admin   administration (ec2-user) : reste sur cette machine
#   ~/.ssh/goodfood_deploy  GitHub Actions (utilisateur deploy, commande forcée) : copiée en
#                           secret d'organisation par scripts/configure-github.sh
set -euo pipefail

for name in goodfood_admin goodfood_deploy; do
  key="$HOME/.ssh/$name"
  if [[ -f $key ]]; then
    echo "$key existe déjà"
  else
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    ssh-keygen -q -t ed25519 -N '' -C "$name" -f "$key"
    echo "$key créée"
  fi
done
