# Clés SSH « viewer » (Headlamp en lecture seule)

**Clé commune à l'équipe** : `equipe.pub`. La clé privée et le jeton Headlamp sont partagés
dans un seul fichier, sur le canal privé de l'équipe. Ils ne vont **jamais** dans un dépôt.

Pour l'utiliser :
1. Enregistrer la clé dans `~/.ssh/goodfood_viewer`, puis `chmod 600 ~/.ssh/goodfood_viewer`.
2. Lancer `k8s/scripts/headlamp.sh`.
3. Ouvrir http://localhost:4466 et coller le jeton.

Sur le nœud, la clé est limitée par `restrict,port-forwarding,permitopen="127.0.0.1:30446"` :
aucun shell et aucune autre redirection (ni l'API Kubernetes, ni les bases). Sans le jeton,
Headlamp n'affiche rien, et le jeton ne permet que la lecture (sans les Secrets).

**Admin** : chaque fichier `*.pub` de ce dossier donne un accès. Après un ajout ou une
suppression, lancer `k8s/scripts/cluster.sh viewers`.

En cas de fuite, il faut changer la clé ET le jeton :
1. Générer une nouvelle clé (`ssh-keygen -t ed25519 -f goodfood_viewer`) et remplacer
   `equipe.pub` par sa partie publique.
2. Lancer `cluster.sh viewers`.
3. Changer le jeton : voir « Rotation du jeton » dans `k8s/README.md`.
