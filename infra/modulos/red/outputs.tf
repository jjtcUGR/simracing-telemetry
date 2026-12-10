output "vpc_id" {
  value = aws_vpc.principal.id
}

output "subred_publica_id" {
  value = aws_subnet.publica.id
}

output "subred_privada_id" {
  value = aws_subnet.privada.id
}

output "sg_aplicacion_id" {
  value = aws_security_group.aplicacion.id
}

output "sg_datos_id" {
  value = aws_security_group.datos.id
}
