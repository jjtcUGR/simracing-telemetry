output "ip_publica" {
  description = "IP pública de la máquina de la aplicación"
  value       = module.computo.ip_publica
}

output "ssh" {
  description = "Comando para entrar en la máquina"
  value       = "ssh ubuntu@${module.computo.ip_publica}"
}

output "urls_api" {
  description = "Health checks de las APIs una vez desplegada la aplicación (Hito 4)"
  value       = [for p in var.puertos_api : "http://${module.computo.ip_publica}:${p}/health"]
}

output "vpc_id" {
  value = module.red.vpc_id
}

output "subred_publica_id" {
  value = module.red.subred_publica_id
}

output "subred_privada_id" {
  value = module.red.subred_privada_id
}

output "sg_aplicacion_id" {
  description = "Security group de la aplicación (el del experimento de drift)"
  value       = module.red.sg_aplicacion_id
}

output "instancia_id" {
  value = module.computo.instancia_id
}

output "volumen_datos_id" {
  value = module.persistencia.volumen_id
}
