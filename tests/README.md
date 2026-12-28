# Tests de release (SCRUM-164)

Avant chaque mise en production, l'image candidate est testée avec le reste de la prod :
tests E2E (Playwright) et tests de charge (k6), sur une stack éphémère lancée dans le runner
GitHub. **Un échec bloque le déploiement.**

```
push sur main ─► CI ─► Deploy : build ─► tests de release ─► deploy ─► tag latest
```

- `.github/workflows/deploy-service.yml` (appelé par le `deploy.yml` de chaque dépôt) pousse
  `ghcr.io/goodfoodteam2/<service>:<commit>`, puis appelle `release-tests.yml` avec ce tag.
- La stack de test prend l'image candidate pour ce service et `latest` pour les autres.
  `latest` n'est déplacé qu'après un déploiement réussi : **`latest` = la prod**.
- Les mêmes tests tournent sur les PR d'infra qui touchent `tests/`, et à la demande
  (Actions > Release tests > Run workflow, profil `release` ou `smoke`).
- Aucun test ne touche la prod : la stack est jetable (pas de volume), avec des secrets de
  test (`test.env`) et le prestataire de paiement simulé de la Commande.

## Rapport

Dans le run GitHub Actions du job « Tests de release » :

- **Summary** : résultat de chaque test E2E, latences p95/p99 par parcours, seuils de charge ;
- **artefact `release-tests-report-<service>`** (14 jours) :
  - `e2e/index.html` : rapport Playwright, avec traces, captures et vidéos des tests en échec ;
  - `load.html` : tableau de bord k6 (débit, latences, erreurs dans le temps) ;
  - `e2e-junit.xml`, `load-summary.md`, `load-summary.json`, `summary.md` ;
  - `stack.log` : journaux de tous les conteneurs.

## Parcours critiques couverts

Tous les appels passent par Kong ; les étapes asynchrones passent par RabbitMQ (événements
`order.*`, `delivery.*`, consommés par la Livraison, la Commande et le Reporting).

| Parcours | Services | Où |
| --- | --- | --- |
| Inscription, connexion, renouvellement du jeton, profil | Auth, Kong | `api.spec.ts` |
| Jetons absents, invalides ou d'un rôle non autorisé refusés (401, 403) | Kong, tous | `api.spec.ts` |
| Restaurants, carte, créneaux de livraison | Catalogue, Livraison | `api.spec.ts` |
| Commande → paiement → préparation → course → livraison → statistiques | Commande, Livraison, Reporting, RabbitMQ | `api.spec.ts` |
| Annulation d'une commande non payée | Commande | `api.spec.ts` |
| **Front client web** : inscription, recherche, carte, panier, commande avec créneau, paiement, suivi jusqu'à « Livrée » | front-web et tous les services | `web-client.spec.ts` |
| Front client web : connexion refusée puis acceptée | front-web, Auth | `web-client.spec.ts` |
| **Back-office** : le franchisé lance puis termine la préparation d'une commande payée | front-admin, Commande | `web-admin.spec.ts` |
| Back-office : l'administrateur voit tableau de bord, statistiques et restaurants | front-admin, Reporting, Catalogue | `web-admin.spec.ts` |
| Back-office : un client est refusé | front-admin, Auth | `web-admin.spec.ts` |
| **App mobile client** : connexion, carte, panier, commande avec créneau, paiement, suivi | front-mobile et tous les services | `mobile-client.spec.ts` |
| **App mobile livreur** : course disponible, prise en charge, départ, livraison | front-mobile, Livraison, Commande | `mobile-courier.spec.ts` |

Charge (`load/release.js`), trois parcours en même temps (profil `release` : 25 + 6 + 12
utilisateurs, ~3 min) :

| Parcours | Seuils |
| --- | --- |
| Navigation du catalogue (restaurants, fiche, carte, créneaux, recherche) | p95 < 800 ms, p99 < 1,5 s |
| Prise de commande (panier, commande, paiement, webhook) | p95 < 1,5 s, p99 < 3 s ; commande payée de bout en bout p95 < 5 s |
| Suivi de livraison (commande, course, position du livreur) | p95 < 800 ms, p99 < 1,5 s |
| Global | < 1 % d'erreurs HTTP, aucune 5xx, > 99 % des vérifications réussies |

Chaque utilisateur simulé a sa propre identité (jeton signé avec la clé de test) et sa propre
IP (`X-Forwarded-For`, cru par Kong depuis le réseau Docker) : les limites de débit de Kong
s'appliquent comme en vrai.

### Limites connues

- **App mobile** : testée dans sa version web (Expo, `react-native-web`). Le build de test
  remplace trois modules natifs sans version web (`mobile/`) : Stripe natif (le paiement passe
  par le prestataire simulé), le stockage sécurisé (localStorage) et `Alert.alert`
  (confirmation du navigateur). La feuille de paiement Stripe native n'est pas couverte.
- La liste des restaurants de l'app mobile est encore une sélection fixe dans l'app
  (`src/catalogue/mockRestaurants.ts`, slugs du seed du Catalogue) : le test passe par
  « Le Comptoir d'Oberkampf ».
- Paiement par Stripe (mode test) non couvert : la stack utilise le prestataire simulé, comme
  les tests des dépôts.
- Les seuils valent pour le runner GitHub (2 cœurs), pas pour la prod : ce sont des garde-fous
  contre les régressions, pas une mesure de capacité.

## Lancer en local

Prérequis : Docker (8 Go de mémoire), Node 22, `gh auth login` avec le droit `read:packages`,
et le dépôt `front-mobile` à côté d'`infra` (branche `develop`).

```bash
gh auth token | docker login ghcr.io -u "$(gh api user -q .login)" --password-stdin
tests/run.sh                      # tout : build mobile web, stack, seed, E2E, charge, arrêt
PROFILE=smoke tests/run.sh        # charge réduite (~30 s)
ORDER_TAG=5519f7ceaacc tests/run.sh   # une image précise pour un service (latest sinon)
```

Pour déboguer, garder la stack :

```bash
tests/run.sh up                   # stack seedée : http://127.0.0.1:18080 (client),
                                  # :18081 (back-office), :18082 (mobile), :18000 (Kong)
tests/run.sh e2e                  # rejouable ; un seul test : cd tests/e2e && npx playwright test -g livreur
tests/run.sh load
tests/run.sh down
```

Comptes de test (stack éphémère seulement) dans `tests/.state/seed.json` après le seed.
Sur un Mac Apple Silicon, les images (amd64) sont émulées : comptez ~10 min de démarrage.

## Fichiers

| Fichier | Rôle |
| --- | --- |
| `run.sh` | orchestration, identique en local et en CI |
| `stack.yml`, `test.env` | stack de test (mêmes images et réglages que `k8s/manifests/goodfood`) |
| `seed/seed.mjs` | données : seed compilé du Catalogue, comptes admin / franchisé / livreur (rôles en base), restaurant de test ouvert 24 h/24 |
| `e2e/` | Playwright : `playwright.config.ts`, `specs/` |
| `load/release.js` | k6 : scénarios, seuils, résumé |
| `mobile/` | build web de l'app mobile : configuration Metro et modules de remplacement, nginx |

## Mise en place

Le jeton d'un job GitHub ne lit que son propre dépôt (plan Free, dépôts privés). Les tests ont
besoin de lire `infra` (ce dossier), `front-mobile` et les images des autres dépôts : secret
**`RELEASE_TESTS_TOKEN`** dans chaque dépôt qui déploie et dans `infra`.

1. Jeton classique GitHub (Settings > Developer settings > Tokens (classic)), droits `repo` et
   `read:packages`, d'un membre de l'organisation.
2. `scripts/set-release-tests-token.sh` (le vérifie puis le pose dans les 9 dépôts).
3. Le `deploy.yml` de chaque dépôt le transmet (`templates/deploy.yml`) :
   `RELEASE_TESTS_TOKEN: ${{ secrets.RELEASE_TESTS_TOKEN }}`.

Jeton absent ou expiré : le job « Tests de release » échoue avec un message explicite et
rien n'est déployé. Le renouveler avec l'étape 2.
