terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Même bucket que la prod (terraform/backend.hcl), état séparé : un apply ici ne peut pas
  # toucher au serveur Docker Compose.
  backend "s3" {
    key          = "goodfood/k8s.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = var.project
      Environment = "k8s"
      ManagedBy   = "terraform"
    }
  }
}
