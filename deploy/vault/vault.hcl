# Coffre de secrets GoodFood (HashiCorp Vault), un seul nœud sur le serveur de production.
#
# - Écoute sur 127.0.0.1 seulement (réseau de l'hôte) : jamais publié, jamais joint par les
#   conteneurs. Seul deploy.sh (root, sur le serveur) le lit. Pas de TLS : le trafic ne
#   quitte pas la boucle locale.
# - Descellement automatique par AWS KMS (clé alias/goodfood-vault-unseal, Terraform) : le
#   coffre repart seul après chaque « Start Lab ». Identifiants AWS : LabInstanceProfile, lus
#   dans les métadonnées de l'instance (d'où le réseau de l'hôte, voir compose.yml).
# - Données chiffrées sur le disque (volume vault-data), clé de chiffrement protégée par KMS.

ui            = false
disable_mlock = true
log_level     = "info"
log_format    = "json"

storage "file" {
  path = "/vault/file"
}

listener "tcp" {
  address     = "127.0.0.1:8200"
  tls_disable = true
}

api_addr = "http://127.0.0.1:8200"

# Région : variable AWS_REGION (runtime.env, lue dans les métadonnées de l'instance)
seal "awskms" {
  kms_key_id = "alias/goodfood-vault-unseal"
}
