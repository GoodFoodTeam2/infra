variable "region" {
  description = "Région AWS. Le Learner Lab AWS Academy n'autorise que us-east-1 et us-west-2."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Préfixe des ressources."
  type        = string
  default     = "goodfood"
}

variable "instance_type" {
  description = <<-EOT
    x86_64 obligatoire (pas d'image SQL Server en ARM). t3.large (8 Go) : toute la stack avec
    de la marge, et la compilation des images possible sur le serveur. Learner Lab : facturé
    seulement pendant les sessions (~0,08 $/h).
  EOT
  type        = string
  default     = "t3.large"
}

variable "volume_size_gb" {
  description = "Disque système (images Docker + données des bases)."
  type        = number
  default     = 30
}

variable "instance_profile" {
  description = "Profil d'instance fourni par le Learner Lab (création de rôles IAM interdite) : SSM + lecture ECR."
  type        = string
  default     = "LabInstanceProfile"
}

variable "admin_public_key_path" {
  description = "Clé SSH d'administration (ec2-user) : scripts/keys.sh la génère."
  type        = string
  default     = "~/.ssh/goodfood_admin.pub"
}

variable "deploy_public_key_path" {
  description = "Clé SSH de GitHub Actions (utilisateur deploy, commande forcée) : scripts/keys.sh la génère."
  type        = string
  default     = "~/.ssh/goodfood_deploy.pub"
}
