# GoodFood — Cluster Kubernetes (k3s)

**La prod GoodFood** tourne sur un cluster **k3s à un seul nœud** (`goodfood-k8s`, EC2
`t3.large`, `us-east-1`) depuis le 21/12/2026. Il a remplacé le serveur Docker Compose
(`goodfood-server`, supprimé le 21/12/2026, disque gardé en snapshot). L'IP fixe de
prod, 184.194.84.45, est passée sur ce nœud, donc les URL n'ont pas changé.

| | |
| --- | --- |
| Distribution | k3s `v1.37.4+k3s1` (version figée dans `terraform/variables.tf`) |
| Désactivé | Traefik (Kong reste l'API Gateway) |
| Inclus | stockage `local-path` (volumes des bases), metrics-server, CoreDNS |
| Ouvert | 80 (front-web), 8080 (back-office), 8000 (Kong), 22 (SSH, clés uniquement) |
| Sécurité | API Kubernetes (6443) par tunnel SSH ; secrets dans un coffre Vault, Secrets chiffrés au repos |
| État Terraform | `goodfood/k8s.tfstate`, séparé de la prod |

**Pourquoi k3s** : un seul binaire, environ 0,5 Go de RAM, il redémarre seul avec le nœud (le
Learner Lab l'arrête toutes les 4 h). EKS coûte 0,10 $/h rien que pour son plan de contrôle,
et kubeadm est trop lourd pour un seul nœud.

## Créer le cluster

```bash
cd k8s/terraform
terraform init -backend-config=../../terraform/backend.hcl
terraform apply            # k3s s'installe au premier démarrage (~1 min)
```

Clé SSH : la même que la prod (`~/.ssh/goodfood_admin`, paire `goodfood-admin`).

## Utiliser le cluster

Après chaque « Start Lab » : `scripts/start.sh` démarre le nœud et attend que le site, le
back-office et les API répondent. Ensuite :

```bash
k8s/scripts/cluster.sh kubeconfig   # une fois : écrit ~/.kube/goodfood-k3s.yaml
k8s/scripts/cluster.sh tunnel       # terminal 1, à laisser ouvert
export KUBECONFIG=~/.kube/goodfood-k3s.yaml
kubectl get pods -A                 # terminal 2
```

`cluster.sh status` (état sans tunnel) et `cluster.sh shell` (shell sur le nœud) sont aussi
disponibles.

## Déployer GoodFood

`manifests/goodfood/` (Kustomize) est l'équivalent de `deploy/docker-compose.yml`. Les noms
d'hôtes sont les mêmes (`kong`, `auth:8080`, `mongo`...), donc Kong fonctionne sans
modification.

```bash
k8s/scripts/ghcr-secret.sh      # une fois : jeton de lecture des images privées
kubectl apply -k k8s/manifests/goodfood
```

Les secrets (mots de passe des bases, clé JWT, clés Stripe) viennent du coffre Vault : voir
[Secrets de production](#secrets-de-production-scrum-166).

| Composant | Objet | Volume |
| --- | --- | --- |
| auth-db (SQL Server Express), catalogue-db (PostgreSQL), mongo (replica set rs0), event-bus (RabbitMQ) | StatefulSet | local-path |
| auth, catalogue, order, delivery, reporting, mailpit | Deployment | auth : clés Data Protection |
| kong (8000), front-web (80), front-admin (8080) | Deployment + Service LoadBalancer (ServiceLB) | |

- Chaque microservice attend ses dépendances (init `wait-for`), comme `depends_on:
  service_healthy` sous Compose.
- Versions des images : `images:` dans `kustomization.yaml`.
- **Fronts** : leur nginx interroge le DNS de Docker (`127.0.0.11`). Sur k3s, le ConfigMap
  `front-nginx` remplace leur `default.conf` pour passer par kube-dns. Pour s'en passer, il
  faudrait rendre le résolveur configurable dans les images des fronts.

## Secrets de production (SCRUM-166)

Les secrets sont dans un **coffre HashiCorp Vault** installé dans le cluster
(`manifests/vault/`). **External Secrets Operator** les recopie dans le Secret
`goodfood/goodfood-secrets` (`manifests/goodfood/secrets.yaml`), que les pods lisent comme
avant. Les microservices ne changent pas.

```
poste admin ──vault.sh (SSH)──▶ Vault (secret/goodfood) ──External Secrets, 1 min──▶ Secret goodfood-secrets ──▶ pods
                                   │ descellement auto
                                   ▼
                          AWS KMS alias/goodfood-vault-unseal
```

| | |
| --- | --- |
| Stockage | Raft intégré, chiffré, volume `local-path` (1 Go) |
| Descellement | AWS KMS (`k8s/terraform/kms.tf`, 1 $/mois) avec le profil d'instance : redémarre seul après chaque Start Lab |
| Accès réseau | port 8200 du nœud, fermé sur Internet ; seul le pod Vault (réseau de l'hôte) obtient les identifiants AWS, les autres pods n'atteignent pas les métadonnées de l'instance |
| Lecture (application) | rôle `goodfood-read` : compte de service `goodfood/goodfood-secrets-reader`, lecture seule de `secret/goodfood`, jetons de 15 min |
| Administration | jeton `admin` (renouvelable, expire après 32 jours sans usage) dans `~/.goodfood/vault.json` sur le poste admin ; le jeton root est révoqué après l'initialisation |
| Journal d'audit | toutes les opérations, valeurs jamais en clair (HMAC) : `vault.sh audit` |
| CI/CD | la clé de déploiement de GitHub n'a aucun accès au coffre ; la CI applique seulement `secrets.yaml` (objets sans valeur) |

### Utilisation

```bash
k8s/scripts/vault.sh status          # coffre descellé ? synchronisation OK ?
k8s/scripts/vault.sh secrets         # clés et versions, valeurs masquées
k8s/scripts/vault.sh set STRIPE_SECRET_KEY   # saisie masquée, puis redémarre les services concernés
k8s/scripts/vault.sh audit 50        # 50 dernières opérations
k8s/scripts/vault.sh backup          # instantané chiffré dans ~/.goodfood/
```

`set` remplace l'ancien `scripts/set-secret.sh` (serveur Compose). Changer un mot de passe de
base dans le coffre ne le change pas dans la base : une rotation complète (base puis coffre)
reste à faire à la main.

### Mise en place (faite une fois)

```bash
terraform -chdir=k8s/terraform apply   # clé KMS de descellement
k8s/scripts/vault.sh install           # Vault + External Secrets Operator
k8s/scripts/vault.sh init              # initialise, importe goodfood-secrets (mêmes valeurs), bascule
```

`init` importe les valeurs du Secret existant, les relit dans le coffre et compare leurs
empreintes. Il place ensuite `goodfood-secrets` sous External Secrets et vérifie que les
valeurs sont identiques : les pods ne redémarrent pas. En cas d'échec, l'ancien Secret est
restauré. Le jeton admin et les 3 clés de récupération (2 nécessaires) sont enregistrés
dans `~/.goodfood/vault.json` : **à sauvegarder hors du Mac** (gestionnaire de mots de passe).

### En cas de problème

- **Coffre scellé ou arrêté** : `goodfood-secrets` garde ses dernières valeurs
  (`deletionPolicy: Retain`), l'application continue de tourner et de redémarrer.
- **Jeton admin expiré ou perdu** : nouveau jeton root avec 2 des clés de récupération
  (`vault operator generate-root`, dans le pod `vault-0`), puis nouveau jeton admin.
- **Clé KMS supprimée** (fin du Learner Lab) : le coffre ne peut plus se desceller. Le Secret
  `goodfood-secrets` garde les valeurs : réinstaller le coffre (supprimer le namespace
  `vault` et ses volumes, `~/.goodfood/vault.json`) puis `vault.sh init`.

## Déploiement continu

Même interface SSH que le serveur Compose. Les workflows des dépôts (`deploy-service.yml`)
ne changent pas : à la bascule, l'IP de prod passe sur ce nœud, et seule la variable
`GOODFOOD_SSH_KNOWN_HOSTS` est à mettre à jour (`scripts/configure-github.sh`).

```
push sur main ─► CI ─► image GHCR ─► SSH deploy@nœud ─► k8s-deploy.sh <service> <commit>
                                                          └► kubectl set image + rollout status
```

- Utilisateur `deploy` : même clé que pour Compose, avec une **commande forcée**
  (`k8s/node/goodfood-ssh`) qui n'accepte que `deploy`, `config` et `status`. Installation et
  mise à jour : `k8s/scripts/setup-deploy.sh`.
- **Retour arrière automatique** : si les nouveaux pods ne sont pas prêts en 5 minutes,
  `rollout undo` est lancé et le job échoue. L'ancienne version continue de servir pendant ce
  temps, donc il n'y a pas de coupure (testé avec un tag inexistant).
- Versions en prod : `/opt/goodfood/k8s/tags.env`. Retour arrière manuel :
  `cluster.sh shell` puis `sudo /opt/goodfood/k8s-deploy.sh order <ancien-commit>`.
- Dépôt infra : un push sur `main` qui touche `k8s/manifests/goodfood/` envoie les manifestes
  (`deploy-infra.yml`). Ils sont appliqués avec les versions de `tags.env` : un changement de
  configuration ne fait jamais revenir une image à une version plus ancienne.

## Visualiser le cluster (SCRUM-168)

**Headlamp** (interface web, dans le cluster) montre les pods, les déploiements, les
services, les journaux et les événements. Sa vue **Map** affiche en direct les liens entre
les objets.
**k9s** (dans le terminal) sert au diagnostic rapide.

Outils écartés :
- Lens : client lourd et licence payante.
- KubeView : peu maintenu, et la vue Map de Headlamp fait mieux.
- Prometheus + Grafana : trop lourd pour 8 Go, et un monitoring existe déjà dans
  `gateway/monitoring`.
- Kiali et Hubble : il faudrait installer un service mesh.

```bash
k8s/scripts/cluster.sh headlamp     # admin : http://localhost:4466 (laisser tourner)
k8s/scripts/cluster.sh token        # jeton à coller dans l'écran de connexion
k8s/scripts/headlamp.sh             # équipe : clé « viewer », sans AWS ni Terraform
```

**Accès de l'équipe** : voir `access/viewers/README.md`. Une clé SSH commune à l'équipe,
limitée sur le nœud à un tunnel vers Headlamp. Elle n'a pas de shell et ne peut atteindre ni
l'API Kubernetes ni les bases (testé : `administratively prohibited`). On retire un accès en
supprimant le fichier `.pub`, puis en lançant `cluster.sh viewers`.

Avec k9s (`brew install k9s`), une fois le tunnel ouvert :
`KUBECONFIG=~/.kube/goodfood-k3s.yaml k9s`.

### Sécurité de l'accès

- **Pas d'exposition publique** : Service NodePort 30446, que le groupe de sécurité n'ouvre
  pas (SSH seul). On n'y accède que par tunnel SSH, avec la clé admin ou une clé « viewer ».
- **Le pod Headlamp n'a aucun droit** : le chart lui donne cluster-admin par défaut, ce qui
  est désactivé ici. Sans jeton, l'API répond 401.
- **Lecture seule** (`manifests/headlamp/rbac.yaml`) : le compte `goodfood-viewer` lit tous
  les objets, ainsi que les journaux, nœuds et métriques. Il **ne lit pas les Secrets** et ne
  peut ni écrire, ni faire `exec` ou `port-forward`. Vérification :

  ```bash
  kubectl auth can-i --list --as=system:serviceaccount:headlamp:goodfood-viewer
  ```
- **Rotation du jeton** :

  ```bash
  kubectl -n headlamp delete secret goodfood-viewer-token
  kubectl apply -f k8s/manifests/headlamp/rbac.yaml
  ```

### Installation

Le contrôleur Helm intégré à k3s installe Headlamp (chart `0.46.0`, version figée). Il n'y a
pas besoin de `helm` en local :

```bash
kubectl apply -f k8s/manifests/headlamp/
```

## Images privées (GHCR)

Les images `ghcr.io/goodfoodteam2/*` sont privées. Le cluster les télécharge avec le Secret
`goodfood/ghcr` : un jeton GitHub **classic** avec seulement le droit `read:packages`.
Créer le jeton :
https://github.com/settings/tokens/new?scopes=read:packages&description=goodfood-k3s-ghcr

Pour l'enregistrer, ou le remplacer quand il expire :

```bash
k8s/scripts/ghcr-secret.sh    # lit le jeton dans le presse-papiers et le vérifie auprès de ghcr.io
```

Les Deployments le référencent avec `imagePullSecrets: [{name: ghcr}]`.

## Bascule depuis Docker Compose (faite le 21/12/2026) et retour arrière

Déroulé de la bascule (coupure de 2 minutes) :
1. Arrêt des conteneurs applicatifs de `goodfood-server`, puis `migrate-data.sh` (volumes
   identiques).
2. L'EIP de prod est retirée de l'état `terraform/` (bloc `removed`, sans la libérer), puis
   importée dans `k8s/terraform` et ouverture des ports 80, 8080 et 8000.
3. `scripts/configure-github.sh` : nouvelle clé d'hôte dans les 9 dépôts.
4. `goodfood-server` arrêté, puis **supprimé** le même jour : le Start Lab le rallumait et
   le Learner Lab arrêtait alors toutes les instances. Son disque est gardé dans le snapshot
   `goodfood-server-final` (`snap-0626a91b8c098f51f`, 30 Go chiffré, ~1,5 $/mois).

**Retour arrière vers Compose** (secours seulement, ce qui a été écrit sur k3s depuis la
bascule serait perdu) : créer un volume depuis le snapshot, lancer une instance AL2023
`t3.large` avec ce volume comme disque système et la clé `goodfood-admin`, lui rattacher
l'EIP (`aws ec2 associate-address --allocation-id eipalloc-009bbb2ad853d84d1 --instance-id
<nouvelle instance>`), relancer les conteneurs (`sudo /opt/goodfood/deploy.sh all`), puis
`scripts/configure-github.sh` avec sa clé d'hôte. Le snapshot contient aussi
`/opt/goodfood/secrets.env` (valeurs du 21/12/2026 ; celles du coffre peuvent avoir changé
depuis : `vault.sh secrets`).

Clé d'hôte : la même IP désigne désormais une autre machine. Ceux qui se connectaient à
l'ancien serveur doivent lancer `ssh-keygen -R 184.194.84.45`.
