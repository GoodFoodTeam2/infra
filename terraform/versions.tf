terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # État dans S3 (bucket créé par scripts/bootstrap-state.sh, valeurs dans backend.hcl).
  # use_lockfile : verrou natif S3, sans table DynamoDB.
  backend "s3" {
    key          = "goodfood/prod.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = var.project
      Environment = "shared"
      ManagedBy   = "terraform"
    }
  }
}
