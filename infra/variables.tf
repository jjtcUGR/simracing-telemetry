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

variable "cidr_vpc" {
  description = "Rango de direcciones de la VPC"
  type        = string
  default     = "10.20.0.0/16"
}

variable "cidr_subred_publica" {
  description = "Subred pública (aplicación)"
  type        = string
  default     = "10.20.1.0/24"
}

variable "cidr_subred_privada" {
  description = "Subred privada (capa de datos, sin salida a Internet)"
  type        = string
  default     = "10.20.2.0/24"
}

variable "zona" {
  description = "Zona de disponibilidad de las subredes, la máquina y el disco"
  type        = string
  default     = "eu-north-1a"
}

variable "ssh_cidr_permitido" {
  description = "Única IP (en formato CIDR, p. ej. 1.2.3.4/32) desde la que se permite SSH"
  type        = string

  validation {
    condition     = can(cidrhost(var.ssh_cidr_permitido, 0)) && var.ssh_cidr_permitido != "0.0.0.0/0"
    error_message = "Indica una IP concreta (x.x.x.x/32); abrir SSH a todo Internet no está permitido."
  }
}

variable "clave_publica_ssh" {
  description = "Clave pública SSH para entrar en la máquina (contenido de ~/.ssh/id_ed25519.pub)"
  type        = string
}

variable "clave_publica_despliegue" {
  description = "Clave pública del usuario 'despliegue' (la privada solo está en GitHub Secrets)"
  type        = string
}

variable "tipo_instancia" {
  description = "Tipo de instancia EC2 (x86_64: las imágenes de GHCR son amd64)"
  type        = string
  default     = "t3.small"
}

variable "puertos_api" {
  description = "Puertos públicos de las APIs (Ingesta y Búsqueda)"
  type        = list(number)
  default     = [8001, 8002]
}

variable "tamano_disco_datos_gb" {
  description = "Tamaño del disco EBS de datos (MongoDB y Redis)"
  type        = number
  default     = 20
}
