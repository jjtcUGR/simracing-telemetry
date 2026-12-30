variable "proyecto" {
  type = string
}

variable "tipo_instancia" {
  type = string
}

variable "subred_id" {
  type = string
}

variable "security_group_ids" {
  type = list(string)
}

variable "clave_publica_ssh" {
  type = string
}

variable "volumen_datos_id" {
  type = string
}

variable "clave_publica_despliegue" {
  type = string
}
