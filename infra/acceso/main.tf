# Acceso de GitHub Actions a AWS sin claves permanentes (OIDC) y con mínimo privilegio.
#
# GitHub firma un token para cada job; AWS lo canjea por credenciales temporales (1 h) de un rol,
# pero solo si el token viene de ESTE repositorio y del contexto indicado. Hay tres roles, uno por
# tarea, y cada uno puede hacer solo lo imprescindible:
#
#   auditor        → terraform plan (solo lectura)               · rama main (CD y auditoría diaria)
#   desplegador    → abrir/cerrar el SSH temporal del despliegue · entorno "produccion"
#   reconciliador  → terraform apply (gestiona la infraestructura) · entorno "reconciliacion" (con aprobación)
#
# Esta raíz la aplica solo el administrador desde su equipo: el CI no puede cambiar sus propios permisos.
#   terraform init -backend-config=../backend.hcl && terraform apply

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }

  backend "s3" {
    key          = "acceso/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Proyecto   = var.proyecto
      Gestion    = "terraform"
      Componente = "acceso-ci"
    }
  }
}

data "aws_caller_identity" "actual" {}

locals {
  cuenta = data.aws_caller_identity.actual.account_id
  bucket = "simracing-tfstate-${local.cuenta}-${var.region}"
  # Estado de la infraestructura principal (el que leen y escriben plan/apply) y su fichero de bloqueo.
  estado = "arn:aws:s3:::${local.bucket}/${var.clave_estado}"
  sub    = "repo:${var.repositorio_github}"
}

# ---------- Proveedor de identidad: AWS confía en los tokens que firma GitHub ----------
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

# Política de confianza común: token de GitHub, para AWS, y del repositorio y contexto indicados.
data "aws_iam_policy_document" "confianza" {
  for_each = {
    auditor       = "${local.sub}:ref:refs/heads/main"
    desplegador   = "${local.sub}:environment:produccion"
    reconciliador = "${local.sub}:environment:reconciliacion"
  }

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [each.value]
    }
  }
}

resource "aws_iam_role" "ci" {
  for_each = data.aws_iam_policy_document.confianza

  name                 = "${var.proyecto}-gha-${each.key}"
  description          = "GitHub Actions (${var.repositorio_github}): ${each.key}"
  assume_role_policy   = each.value.json
  max_session_duration = 3600
}

# ---------- auditor: solo lectura ----------
data "aws_iam_policy_document" "auditor" {
  statement {
    sid       = "LeerInfraestructura"
    actions   = ["ec2:Describe*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "ListarBucketEstado"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.bucket}"]
  }

  statement {
    sid       = "LeerEstado"
    actions   = ["s3:GetObject"]
    resources = [local.estado]
  }

  # terraform plan bloquea el estado mientras se ejecuta: crea y borra el fichero .tflock.
  statement {
    sid       = "BloquearEstado"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.estado}.tflock"]
  }
}

# ---------- desplegador: solo abrir y cerrar reglas en el security group de la aplicación ----------
data "aws_iam_policy_document" "desplegador" {
  statement {
    sid = "SshTemporal"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupIngress",
    ]
    resources = ["arn:aws:ec2:${var.region}:${local.cuenta}:security-group/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Name"
      values   = ["${var.proyecto}-sg-aplicacion"]
    }
  }
}

# ---------- reconciliador: gestiona la infraestructura, pero solo en la región de la UE ----------
data "aws_iam_policy_document" "reconciliador" {
  statement {
    sid       = "GestionarInfraestructura"
    actions   = ["ec2:*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  # Freno de costes: nunca puede lanzar máquinas más grandes que las previstas.
  statement {
    sid       = "SoloInstanciasPequenas"
    effect    = "Deny"
    actions   = ["ec2:RunInstances"]
    resources = ["arn:aws:ec2:*:*:instance/*"]

    condition {
      test     = "StringNotEquals"
      variable = "ec2:InstanceType"
      values   = var.tipos_instancia_permitidos
    }
  }

  statement {
    sid       = "ListarBucketEstado"
    actions   = ["s3:ListBucket"]
    resources = ["arn:aws:s3:::${local.bucket}"]
  }

  statement {
    sid       = "LeerEscribirEstado"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [local.estado, "${local.estado}.tflock"]
  }
}

locals {
  politicas = {
    auditor       = data.aws_iam_policy_document.auditor.json
    desplegador   = data.aws_iam_policy_document.desplegador.json
    reconciliador = data.aws_iam_policy_document.reconciliador.json
  }
}

resource "aws_iam_role_policy" "ci" {
  for_each = local.politicas

  name   = "minimo-privilegio"
  role   = aws_iam_role.ci[each.key].id
  policy = each.value
}
