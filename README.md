# GoodFood — Infrastructure de production (AWS)

Toute la plateforme GoodFood tourne sur **un seul serveur EC2** (`t3.large`, `us-east-1`)
avec Docker Compose, dans le **Learner Lab AWS Academy** de l'équipe.

| URL | Rôle |
| --- | --- |
| `http://<IP>` | front-web (clients) |
| `http://<IP>:8080` | front-admin (back-office) |
| `http://<IP>:8000` | API Gateway Kong (app mobile, tests) |

IP fixe (Elastic IP) : `terraform -chdir=terraform output urls`.

> **Learner Lab** : le serveur s'arrête à la fin de chaque session et redémarre au
> « Start Lab » suivant (la stack repart seule, ~2 min). Les déploiements GitHub ne passent
> que pendant une session ; sinon le job échoue avec un message clair, à relancer.
> **Le jour de la démo : Start Lab au moins 10 minutes avant.**

## Architecture

```
Internet ──► :80   front-web   (nginx) ─┐
         ──► :8080 front-admin (nginx) ─┼─► kong:8000 ─► auth ─────► auth-db (SQL Server Express)
         ──► :8000 kong ────────────────┘              ├► catalogue ► catalogue-db (PostgreSQL)
                                                       ├► order ────┐
                                                       ├► delivery ─┼► mongo (bases order, delivery, reporting)
                                                       └► reporting ┘
                         order, delivery, reporting ◄──► event-bus (RabbitMQ, exchange goodfood.events)
                         auth ──► mailpit (e-mails capturés, aucun envoi réel)
```

- Les fronts relaient `/auth`, `/catalogue`, `/order`, `/delivery`, `/reporting` à Kong :
  mêmes appels relatifs qu'avec le proxy Vite en développement, pas de CORS.
- Bases, Event Bus et Mailpit écoutent sur `127.0.0.1` seulement : `scripts/tunnel.sh`.
- **Secrets dans un coffre HashiCorp Vault** sur le serveur (voir [Coffre de secrets](#coffre-de-secrets-vault)) :
  ni dans un dépôt, ni dans GitHub, ni dans l'état Terraform, ni en clair sur le disque.
- Le Learner Lab interdit IAM : le serveur utilise `LabInstanceProfile`, et aucune clé AWS
  n'est donnée à GitHub (elles expirent toutes les 4 h).

## Déploiement continu

```
push sur main ─► CI ─► Deploy ─► image sur GHCR ─► SSH deploy@serveur ─► deploy.sh <service> <commit>
```

- Chaque dépôt a un `.github/workflows/deploy.yml` (modèle : `templates/deploy.yml`) qui
  appelle `.github/workflows/deploy-service.yml` de ce dépôt.
- Déclenché quand la CI de `main` réussit (`auth` : à chaque push sur `main`, pas de CI).
  Manuel : Actions > Deploy > Run workflow (branche `main`).
- Images : `ghcr.io/goodfoodteam2/<service>:<commit>`, privées. Le serveur les télécharge
  avec le jeton GitHub du job, valable le temps du job.
- Clé SSH de déploiement (secret `DEPLOY_SSH_KEY` de chaque dépôt : plan GitHub Free) : **commande forcée**, elle
  ne peut lancer que `deploy`, `config`, `all` et `status` (`/usr/local/bin/goodfood-ssh`).
- Ce dépôt : un push sur `main` qui touche `deploy/` envoie `docker-compose.yml` et
  `deploy.sh` au serveur et met toute la stack à jour.
- Versions en production : `/opt/goodfood/tags.env`. **Retour arrière** :
  `scripts/server.sh shell` puis `sudo /opt/goodfood/deploy.sh order <ancien-commit>`
  (image encore présente), ou revert sur `main`.

## Exploitation

Le Learner Lab arrête le serveur à la fin de chaque session (~4 h), et « Start Lab » ne le
redémarre pas. Après « Start Lab » (AWS CLI seulement, ni Terraform ni clé SSH) :

```bash
scripts/start.sh                  # identifiants : AWS Details > AWS CLI > Show, collés dans ~/.aws/credentials
```

Le script démarre l'EC2 et attend que le site, le back-office et les API répondent (~1 min).

```bash
scripts/server.sh status          # EC2, conteneurs, mémoire, URL publiques
scripts/server.sh logs order      # journaux d'un conteneur
scripts/server.sh config          # envoie deploy/ et met la stack à jour
scripts/server.sh shell           # shell sur le serveur
scripts/server.sh secrets         # secrets de production (lus dans le coffre)
scripts/set-secret.sh NOM         # ajoute ou remplace un secret (valeur dans le presse-papier)
scripts/vault.sh status|audit     # état du coffre, derniers accès
scripts/tunnel.sh mailpit         # http://localhost:8025 (e-mails de réinitialisation)
scripts/tunnel.sh rabbitmq        # http://localhost:15672
scripts/build-on-server.sh ../catalogue catalogue origin/develop production
                                  # construit et déploie une branche sans passer par GitHub
```

## Mise en place (une fois)

Prérequis : `brew install awscli terraform jq gh`. Identifiants AWS : page du Learner Lab >
AWS Details > AWS CLI > Show, copiés dans `~/.aws/credentials` (à refaire à chaque session).

```bash
scripts/keys.sh                     # ~/.ssh/goodfood_admin et ~/.ssh/goodfood_deploy
scripts/bootstrap-state.sh          # bucket S3 de l'état Terraform + terraform/backend.hcl
terraform -chdir=terraform init -backend-config=backend.hcl
terraform -chdir=terraform apply
scripts/configure-github.sh         # secret + variables GitHub des 9 dépôts
scripts/server.sh config            # première configuration de la stack
scripts/vault.sh init               # coffre de secrets (génère les secrets), puis déploiement
```

## Coffre de secrets (Vault)

```
deploy.sh (root) ──AppRole « deploy », lecture seule──► Vault 127.0.0.1:8200 ──► KMS (descellement)
     │                                                      └ goodfood/production (KV v2, chiffré)
     └─► /run/goodfood/secrets.env (mémoire, effacé en fin de script) ─► docker compose up
```

- **HashiCorp Vault** (`hashicorp/vault:2.2.2`, [`deploy/vault/`](deploy/vault/)) : un projet
  Compose à part (`goodfood-vault`), démarré par `deploy.sh` avant la stack. Il écoute sur
  `127.0.0.1:8200` seulement (réseau de l'hôte) : ni Internet ni les conteneurs ne le joignent.
- **Descellement automatique par AWS KMS** (clé `alias/goodfood-vault-unseal`, Terraform) avec
  les identifiants de `LabInstanceProfile` : le coffre repart seul après chaque « Start Lab ».
  Les données du coffre sont chiffrées sur le disque ; sans la clé KMS, elles sont illisibles.
- **Deux rôles AppRole**, jetons de 15 min utilisables depuis `127.0.0.1` seulement :
  `deploy` (lecture seule, chaque déploiement, y compris depuis GitHub Actions) et `admin`
  (lecture et écriture : `scripts/set-secret.sh`, `scripts/server.sh secrets`). Leurs
  identifiants sont dans `/opt/goodfood/vault-auth/` (root seulement). La clé SSH de GitHub
  ne peut lancer ni `secret-set` ni `secrets` (commande forcée `goodfood-ssh`).
- **Aucun jeton root** : celui de l'initialisation est révoqué aussitôt. La **clé de
  récupération** (`vault operator generate-root`) est enregistrée sur le poste qui lance
  `scripts/vault.sh init` (`~/.goodfood/vault-recovery-key.json`) : la ranger dans le
  gestionnaire de mots de passe de l'équipe, puis effacer le fichier.
- **Journal d'audit** (`/vault/logs/audit.log`, valeurs masquées par HMAC) :
  `scripts/vault.sh audit`. **Historique** : chaque `set-secret.sh` crée une version, les
  précédentes restent lisibles (`vault kv get -version=N`, rôle admin).
- Les conteneurs reçoivent toujours leurs secrets en variables d'environnement : les
  microservices ne changent pas.

**Passage au coffre** (serveur existant, une fois, avant de fusionner cette branche sur
`main`) : `scripts/vault.sh init` depuis la branche. Il installe `deploy/` sur le serveur,
importe `/opt/goodfood/secrets.env` dans le coffre (les bases gardent leurs mots de passe),
efface ce fichier, puis redéploie. Prérequis : `terraform apply` (clé KMS). Tant que le coffre
n'est pas initialisé, tout déploiement s'arrête avant de toucher la stack.

## Coûts (crédit Learner Lab de 50 $)

| Poste | Prix |
| --- | --- |
| EC2 t3.large (seulement pendant les sessions) | ~0,08 $/h |
| Elastic IP | ~0,005 $/h (~3,6 $/mois, même serveur arrêté) |
| EBS gp3 30 Go | ~2,4 $/mois |
| Clé KMS (descellement de Vault) | 1 $/mois |

Environ 10 à 20 $ jusqu'à la soutenance. Crédit restant : page du Learner Lab.

**Après la soutenance** : `terraform -chdir=terraform destroy` supprime tout (bases
comprises ; la clé KMS du coffre est supprimée au bout de 30 jours).
