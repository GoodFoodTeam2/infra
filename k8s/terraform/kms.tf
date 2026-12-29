# Clé de descellement du coffre de secrets (HashiCorp Vault, k8s/manifests/vault).
# Vault chiffre sa clé maîtresse avec cette clé KMS : il se descelle seul au démarrage du
# nœud, sans clé à saisir. Il l'utilise avec les identifiants du profil d'instance
# (LabInstanceProfile), seul le pod Vault y a accès (réseau de l'hôte, voir vault.yaml).
# Coût : 1 $/mois.
resource "aws_kms_key" "vault_unseal" {
  description             = "${var.project} : descellement du coffre de secrets Vault (k3s)"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = {
    Name = "${var.project}-vault-unseal"
  }
}

resource "aws_kms_alias" "vault_unseal" {
  # Nom repris dans la configuration de Vault (k8s/manifests/vault/vault.yaml)
  name          = "alias/${var.project}-vault-unseal"
  target_key_id = aws_kms_key.vault_unseal.key_id
}
