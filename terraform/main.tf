# Ressources communes à GoodFood sur AWS Academy Learner Lab.
#
# Depuis la bascule vers Kubernetes, la prod tourne sur le nœud k3s (k8s/terraform). L'ancien
# serveur Docker Compose a été supprimé ; une copie de son disque est gardée en snapshot
# (goodfood-server-final, voir k8s/README.md « Retour arrière »).
#
# Il ne reste ici que la paire de clés d'administration, utilisée par le nœud k3s.

resource "aws_key_pair" "admin" {
  key_name   = "${var.project}-admin"
  public_key = file(pathexpand(var.admin_public_key_path))
}

# L'IP fixe de prod (184.194.84.45) est passée au nœud k3s (k8s/terraform) lors de la
# bascule vers Kubernetes : retirée de cet état sans être libérée.
removed {
  from = aws_eip.server

  lifecycle {
    destroy = false
  }
}
