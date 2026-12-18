# Qualité du code avec SonarQube Cloud

SCRUM-165 couvre les dix dépôts GoodFoodTeam2. Le job **SonarQube Quality Gate**
attend le verdict de Sonar sur une PR et passe en erreur si le Quality Gate
échoue. Les analyses lancées sur la branche principale publient le résultat
sans attendre ce verdict. La CI analyse les pushs sur main et les PR vers main avec l’offre Sonar Free.
Front mobile utilise develop, sa branche d’intégration actuelle. La variable
SONAR_MAIN_BRANCH de ce dépôt permet de passer à main quand elle existe. Les
autres PR conservent leurs vérifications existantes. Avec une offre Sonar
permettant d’analyser toutes les cibles, la variable GitHub
SONAR_ANALYZE_OTHER_PR_TARGETS=true étend l’analyse aux autres PR.

## Activer l’intégration

1. Dans SonarQube Cloud (région EU), connecter l’organisation GitHub GoodFoodTeam2.
   Accorder l’accès de l’application uniquement aux dix dépôts concernés.
2. Importer les dépôts comme projets **privés**, avec le profil de qualité
   habituel et le Quality Gate **Sonar way**. L’offre Free limite la somme des
   lignes de code analysées à 50 000 et l’organisation à cinq membres. Donner
   l’accès aux projets aux membres de l’équipe dans cette limite.
3. Désactiver l’analyse automatique Sonar sur chaque projet s’il l’a activée.
   Les workflows GitHub Actions produisent les rapports de couverture et les
   transmettent à Sonar.
4. Dans **Settings → Secrets and variables → Actions** de chaque dépôt,
   créer le secret SONAR_TOKEN et la variable SONAR_ORGANIZATION (clé Sonar
   de l’organisation). Le workflow utilise GoodFoodTeam2_<dépôt> comme clé
   de projet par défaut. Si l’import a généré une clé différente, ajouter
   la variable de dépôt SONAR_PROJECT_KEY avec la clé affichée par Sonar.
5. Dans les réglages **Branches and Pull Requests** de chaque projet Sonar,
   nommer sa branche principale main, ou develop pour Front mobile. Certains
   dépôts ont une autre branche par défaut sur GitHub. Laisser finir une
   première analyse de la branche retenue, puis vérifier qu’une PR qui la
   cible affiche le résultat Sonar et le lien vers le détail. Cette première
   analyse sert de référence pour le code nouveau.

Ne pas publier le jeton dans le dépôt. Les runs de PR venant d’un fork ne
reçoivent pas les secrets GitHub Actions. L’accès Sonar et la décoration des
PR passent par l’application officielle de SonarQube Cloud.

## Rapports par dépôt

| Dépôts | Rapport importé |
| --- | --- |
| Catalogue et Commande | LCOV des tests Jest |
| Front web, Front admin et Front mobile | LCOV des tests Vitest |
| Auth et Reporting | OpenCover de Coverlet, via le Scanner .NET |
| Livraison | LCOV de cargo-llvm-cov et JSON Clippy |
| Gateway et Infra | Analyse des fichiers de configuration et d’infrastructure pris en charge, sans rapport de couverture unitaire |

Les fichiers Rust sont analysés nativement avec l’import Clippy. À la passerelle,
les tests Kong continuent à vérifier le plugin Lua, un langage absent de la
liste des analyseurs natifs de SonarQube Cloud.

## Lire le résultat d’une PR

Dans l’onglet **Checks** de la PR, ouvrir **SonarQube Quality Gate** et consulter
le lien vers le projet Sonar. L’intégration GitHub Sonar affiche aussi le verdict
directement sur la PR. Dans Sonar, ouvrir **New Code** pour voir les lignes à
couvrir, les issues, les points de sécurité à examiner et les duplications.
**Sonar way** exige notamment 80 % de couverture et au plus 3 % de duplication
sur le code nouveau, avec les conditions de fiabilité et de sécurité incorporées
au Quality Gate.

Avec GitHub Free, les dépôts privés peuvent afficher un check rouge mais GitHub
ne peut pas empêcher leur fusion en fonction de ce check. Tant que ce plan est
en place, l’équipe vérifie le verdict avant de fusionner. Avec GitHub Team ou
Enterprise, appliquer une règle sur la branche principale qui exige une PR et la réussite du
check **SonarQube Quality Gate**, sans contournement pour les rôles qui
fusionnent. Valider la règle sur une PR de test dont le Quality Gate échoue
avant de la généraliser.

Voir les [offres SonarQube Cloud](https://docs.sonarsource.com/sonarqube-cloud/administering-sonarcloud/managing-subscription/subscription-plans),
[intégration GitHub](https://docs.sonarsource.com/sonarqube-cloud/discovering-sonarcloud/integration-with-devops-platforms/github),
[protection des branches GitHub](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches).
