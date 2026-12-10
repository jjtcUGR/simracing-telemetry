# Bootstrap: crea UNA sola vez el bucket S3 donde se guarda el estado remoto de Terraform.
# Usa estado local (no puede guardarse en un bucket que aún no existe).
#   cd infra/bootstrap && terraform init && terraform apply

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}

variable "region" {
  description = "Región de AWS (UE, por RGPD)"
  type        = string
  default     = "eu-north-1"
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Proyecto   = "simracing-telemetry"
      Gestion    = "terraform"
      Componente = "estado-remoto"
    }
  }
}

data "aws_caller_identity" "actual" {}

resource "aws_s3_bucket" "estado" {
  bucket = "simracing-tfstate-${data.aws_caller_identity.actual.account_id}-${var.region}"
}

# Versionado: si el estado se corrompe, se puede volver a una versión anterior.
resource "aws_s3_bucket_versioning" "estado" {
  bucket = aws_s3_bucket.estado.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Cifrado en reposo: el estado puede contener datos sensibles.
resource "aws_s3_bucket_server_side_encryption_configuration" "estado" {
  bucket = aws_s3_bucket.estado.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# El bucket nunca puede hacerse público.
resource "aws_s3_bucket_public_access_block" "estado" {
  bucket                  = aws_s3_bucket.estado.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "bucket_estado" {
  description = "Nombre del bucket: va en infra/backend.hcl"
  value       = aws_s3_bucket.estado.bucket
}
