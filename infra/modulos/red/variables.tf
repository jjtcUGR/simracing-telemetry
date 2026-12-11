variable "proyecto" {
  type = string
}

variable "cidr_vpc" {
  type = string
}

variable "cidr_subred_publica" {
  type = string
}

variable "cidr_subred_privada" {
  type = string
}

variable "zona" {
  type = string
}

variable "ssh_cidr_permitido" {
  type = string
}

variable "puertos_api" {
  type = list(number)
}
