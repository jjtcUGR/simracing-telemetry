terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }

  # Estado remoto en S3 con bloqueo nativo (use_lockfile): dos ejecuciones a la vez no pueden
  # corromperlo. El bucket se indica en backend.hcl (fuera de git):
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    key          = "hito3/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Proyecto = var.proyecto
      Gestion  = "terraform"
    }
  }
}
