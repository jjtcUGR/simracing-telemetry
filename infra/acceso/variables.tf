variable "region" {
  description = "Región de AWS. Debe estar en la UE (RGPD)."
  type        = string
  default     = "eu-north-1"

  validation {
    condition     = startswith(var.region, "eu-")
    error_message = "La región debe estar en la Unión Europea (eu-*)."
  }
}

variable "proyecto" {
  description = "Prefijo de nombres y etiqueta de todos los recursos"
  type        = string
  default     = "simracing-telemetry"
}

variable "repositorio_github" {
  description = "Único repositorio (propietario/nombre) cuyos workflows pueden asumir los roles"
  type        = string
  default     = "jjtcUGR/simracing-telemetry"
}

variable "clave_estado" {
  description = "Ruta, dentro del bucket, del estado de la infraestructura principal (infra/providers.tf)"
  type        = string
  default     = "hito3/terraform.tfstate"
}

variable "tipos_instancia_permitidos" {
  description = "Tipos de instancia que el reconciliador puede lanzar"
  type        = list(string)
  default     = ["t3.micro", "t3.small"]
}
