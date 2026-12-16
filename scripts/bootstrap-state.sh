#!/usr/bin/env bash
# Crée (une fois) le bucket S3 de l'état Terraform et écrit terraform/backend.hcl.
set -euo pipefail
cd "$(dirname "$0")/.."

REGION=${REGION:-us-east-1}
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET="goodfood-tfstate-$ACCOUNT"

if aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  echo "Bucket $BUCKET déjà présent"
else
  # us-east-1 n'accepte pas de LocationConstraint
  if [[ $REGION == us-east-1 ]]; then
    aws s3api create-bucket --bucket "$BUCKET" --region "$REGION"
  else
    aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" \
      --create-bucket-configuration LocationConstraint="$REGION"
  fi
  aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  echo "Bucket $BUCKET créé"
fi

cat >terraform/backend.hcl <<EOF
bucket = "$BUCKET"
region = "$REGION"
EOF
echo "terraform/backend.hcl écrit. Ensuite : terraform -chdir=terraform init -backend-config=backend.hcl"
