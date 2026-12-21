# Clés SSH « viewer » (Headlamp en lecture seule)

Une clé publique par personne : `prenom.pub` (clé **publique** seulement).

1. La personne génère sa clé : `ssh-keygen -t ed25519 -f ~/.ssh/goodfood_viewer` et envoie
   `~/.ssh/goodfood_viewer.pub`.
2. L'admin l'ajoute ici, puis : `k8s/scripts/cluster.sh viewers` (remplace toutes les clés
   du nœud par celles de ce dossier ; retirer un fichier = retirer l'accès).
3. L'admin lui transmet le jeton (`k8s/scripts/cluster.sh token`) par un canal privé.
4. La personne lance `k8s/scripts/headlamp.sh` et ouvre http://localhost:4466.

Sur le nœud, chaque clé est limitée par `restrict,port-forwarding,permitopen="127.0.0.1:30446"` :
aucun shell, aucune autre redirection (ni l'API Kubernetes, ni les bases).
