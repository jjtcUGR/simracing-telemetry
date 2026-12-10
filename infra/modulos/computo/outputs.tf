output "instancia_id" {
  value = aws_instance.aplicacion.id
}

output "ip_publica" {
  value = aws_instance.aplicacion.public_ip
}
