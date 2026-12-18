# Infrastructure GoodFood sur AWS Academy Learner Lab : un serveur EC2 + Docker Compose.
# Le Learner Lab interdit IAM (rôles, OIDC) : le serveur utilise LabInstanceProfile, et
# GitHub Actions déploie par SSH avec une clé dédiée (voir README.md).

# --- Réseau : VPC par défaut (sous-réseaux publics, pas de NAT payant) ----------------------

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# Zones où le type d'instance est proposé (toutes ne l'ont pas dans us-east-1)
data "aws_ec2_instance_type_offerings" "available" {
  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
  location_type = "availability-zone"
}

data "aws_subnet" "default" {
  for_each = toset(data.aws_subnets.default.ids)
  id       = each.value
}

locals {
  subnet_id = sort([
    for s in data.aws_subnet.default : s.id
    if contains(data.aws_ec2_instance_type_offerings.available.locations, s.availability_zone)
  ])[0]
}

resource "aws_security_group" "server" {
  name        = "${var.project}-server"
  description = "GoodFood : fronts, API Gateway et SSH (cles uniquement)"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "front-web"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "front-admin (back-office)"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "API Gateway Kong (app mobile, tests)"
    from_port   = 8000
    to_port     = 8000
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    # GitHub Actions déploie depuis des IP variables : SSH ouvert, mais clés uniquement
    # (mots de passe désactivés) et clé de déploiement limitée à une commande forcée.
    description = "SSH (deploiement GitHub Actions, administration)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# --- Serveur ----------------------------------------------------------------------------

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_key_pair" "admin" {
  key_name   = "${var.project}-admin"
  public_key = file(pathexpand(var.admin_public_key_path))
}

resource "aws_instance" "server" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = local.subnet_id
  vpc_security_group_ids = [aws_security_group.server.id]
  iam_instance_profile   = var.instance_profile
  key_name               = aws_key_pair.admin.key_name

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    deploy_public_key = trimspace(file(pathexpand(var.deploy_public_key_path)))
  })

  root_block_device {
    volume_type = "gp3"
    volume_size = var.volume_size_gb
    encrypted   = true
  }

  metadata_options {
    http_tokens = "required"
    # 1 saut : les conteneurs (réseau bridge) n'atteignent pas les métadonnées de l'instance
    http_put_response_hop_limit = 1
  }

  credit_specification {
    # standard : jamais de crédits CPU facturés en plus
    cpu_credits = "standard"
  }

  tags = {
    Name = "${var.project}-server"
  }

  lifecycle {
    # Une nouvelle AMI ou un nouveau script de démarrage ne doit pas recréer le serveur
    # (et effacer les bases).
    ignore_changes = [ami, user_data]
  }
}

# IP fixe : elle survit aux arrêts du serveur (fin de session du Learner Lab)
resource "aws_eip" "server" {
  domain   = "vpc"
  instance = aws_instance.server.id

  tags = {
    Name = "${var.project}-server"
  }
}

# --- Coffre de secrets (HashiCorp Vault, deploy/vault/) -----------------------------------

# Descellement automatique du coffre : Vault chiffre sa clé maîtresse avec cette clé KMS,
# appelée avec les identifiants de LabInstanceProfile. Le coffre repart seul après chaque
# « Start Lab », sans que personne ne saisisse de clé de descellement.
# Supprimer cette clé rend le coffre illisible : délai de suppression maximal (30 jours).
resource "aws_kms_key" "vault_unseal" {
  description             = "GoodFood : descellement automatique de Vault"
  key_usage               = "ENCRYPT_DECRYPT"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "${var.project}-vault-unseal"
  }
}

# Nom fixe, lu par deploy/vault/vault.hcl
resource "aws_kms_alias" "vault_unseal" {
  name          = "alias/${var.project}-vault-unseal"
  target_key_id = aws_kms_key.vault_unseal.key_id
}
