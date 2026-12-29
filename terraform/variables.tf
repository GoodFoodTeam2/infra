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

variable "admin_public_key_path" {
  description = "Clé SSH d'administration (ec2-user) : scripts/keys.sh la génère."
  type        = string
  default     = "~/.ssh/goodfood_admin.pub"
}
