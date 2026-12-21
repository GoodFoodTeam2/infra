# Prod GoodFood : k3s sur un seul nœud EC2 (remplace le serveur Docker Compose de terraform/).
# Ouverts : 80 (front-web), 8080 (back-office), 8000 (Kong), 22 (SSH, clés uniquement).
# L'API Kubernetes (6443) n'est pas ouverte : accès par tunnel SSH (k8s/scripts/cluster.sh).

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

resource "aws_security_group" "k8s" {
  name        = "${var.project}-k8s"
  description = "GoodFood k3s : SSH uniquement (API Kubernetes par tunnel)"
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
    description = "SSH (cles uniquement) : administration et tunnel vers API Kubernetes"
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

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_key_pair" "admin" {
  key_name = var.admin_key_name
}

resource "aws_instance" "k8s" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = local.subnet_id
  vpc_security_group_ids = [aws_security_group.k8s.id]
  iam_instance_profile   = var.instance_profile
  key_name               = data.aws_key_pair.admin.key_name

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    k3s_version = var.k3s_version
  })

  root_block_device {
    volume_type = "gp3"
    volume_size = var.volume_size_gb
    encrypted   = true
  }

  metadata_options {
    http_tokens = "required"
    # 1 saut : les pods n'atteignent pas les métadonnées de l'instance
    http_put_response_hop_limit = 1
  }

  credit_specification {
    cpu_credits = "standard"
  }

  tags = {
    Name = "${var.project}-k8s"
  }

  lifecycle {
    # Une nouvelle AMI ou un nouveau script ne doit pas recréer le nœud (et ses volumes)
    ignore_changes = [ami, user_data]
  }
}

# IP fixe de prod (184.194.84.45), reprise au serveur Docker Compose lors de la bascule : les
# URL publiques, l'app mobile et le webhook Stripe ne changent pas. Elle survit aux arrêts du
# Learner Lab.
import {
  to = aws_eip.prod
  id = "eipalloc-009bbb2ad853d84d1"
}

resource "aws_eip" "prod" {
  domain   = "vpc"
  instance = aws_instance.k8s.id

  tags = {
    Name = "${var.project}-prod"
  }
}
