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
    x86_64 obligatoire (pas d'image SQL Server en ARM). t3.large (8 Go) : la stack Docker
    Compose utilise ~1,5 Go, k3s ajoute ~0,5 Go. Facturé seulement pendant les sessions.
  EOT
  type        = string
  default     = "t3.large"
}

variable "volume_size_gb" {
  description = "Disque système (images des conteneurs + volumes des bases, local-path)."
  type        = number
  default     = 30
}

variable "k3s_version" {
  description = "Version de k3s, figée (canal stable : https://update.k3s.io/v1-release/channels)."
  type        = string
  default     = "v1.37.4+k3s1"
}

variable "instance_profile" {
  description = "Profil d'instance fourni par le Learner Lab (création de rôles IAM interdite)."
  type        = string
  default     = "LabInstanceProfile"
}

variable "admin_key_name" {
  description = "Paire de clés d'administration, créée par la racine Terraform de la prod (terraform/)."
  type        = string
  default     = "goodfood-admin"
}
