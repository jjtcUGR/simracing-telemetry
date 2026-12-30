# Infraestructura del proyecto: tres capas en módulos independientes.

module "red" {
  source = "./modulos/red"

  proyecto            = var.proyecto
  cidr_vpc            = var.cidr_vpc
  cidr_subred_publica = var.cidr_subred_publica
  cidr_subred_privada = var.cidr_subred_privada
  zona                = var.zona
  ssh_cidr_permitido  = var.ssh_cidr_permitido
  puertos_api         = var.puertos_api
}

module "persistencia" {
  source = "./modulos/persistencia"

  proyecto  = var.proyecto
  zona      = var.zona
  tamano_gb = var.tamano_disco_datos_gb
}

module "computo" {
  source = "./modulos/computo"

  proyecto           = var.proyecto
  tipo_instancia     = var.tipo_instancia
  subred_id          = module.red.subred_publica_id
  security_group_ids = [module.red.sg_aplicacion_id]
  clave_publica_ssh  = var.clave_publica_ssh

  clave_publica_despliegue = var.clave_publica_despliegue
  volumen_datos_id         = module.persistencia.volumen_id
}
