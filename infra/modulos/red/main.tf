# Capa de red: VPC, subred pública y privada, tablas de rutas y security groups.

resource "aws_vpc" "principal" {
  cidr_block           = var.cidr_vpc
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.proyecto}-vpc" }
}

# Puerta de enlace a Internet: solo la usa la subred pública.
resource "aws_internet_gateway" "principal" {
  vpc_id = aws_vpc.principal.id
  tags   = { Name = "${var.proyecto}-igw" }
}

# ---------- Subred pública: la máquina de la aplicación ----------
resource "aws_subnet" "publica" {
  vpc_id                  = aws_vpc.principal.id
  cidr_block              = var.cidr_subred_publica
  availability_zone       = var.zona
  map_public_ip_on_launch = false # la IP pública se pide explícitamente en la instancia
  tags                    = { Name = "${var.proyecto}-subred-publica", Tipo = "publica" }
}

resource "aws_route_table" "publica" {
  vpc_id = aws_vpc.principal.id
  tags   = { Name = "${var.proyecto}-rutas-publica" }
}

resource "aws_route" "publica_a_internet" {
  route_table_id         = aws_route_table.publica.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.principal.id
}

resource "aws_route_table_association" "publica" {
  subnet_id      = aws_subnet.publica.id
  route_table_id = aws_route_table.publica.id
}

# ---------- Subred privada: capa de datos, sin ruta a Internet ----------
resource "aws_subnet" "privada" {
  vpc_id            = aws_vpc.principal.id
  cidr_block        = var.cidr_subred_privada
  availability_zone = var.zona
  tags              = { Name = "${var.proyecto}-subred-privada", Tipo = "privada" }
}

# Solo tiene la ruta local de la VPC (implícita): ni entra ni sale tráfico de Internet.
resource "aws_route_table" "privada" {
  vpc_id = aws_vpc.principal.id
  tags   = { Name = "${var.proyecto}-rutas-privada" }
}

resource "aws_route_table_association" "privada" {
  subnet_id      = aws_subnet.privada.id
  route_table_id = aws_route_table.privada.id
}

# ---------- Security group de la aplicación ----------
resource "aws_security_group" "aplicacion" {
  name        = "${var.proyecto}-sg-aplicacion"
  description = "APIs publicas y SSH solo desde la IP del administrador"
  vpc_id      = aws_vpc.principal.id
  tags        = { Name = "${var.proyecto}-sg-aplicacion" }
}

# Cada regla es un recurso propio: Terraform detecta con precisión si alguien la modifica.
resource "aws_vpc_security_group_ingress_rule" "ssh_admin" {
  security_group_id = aws_security_group.aplicacion.id
  description       = "SSH solo desde la IP del administrador"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.ssh_cidr_permitido
  tags              = { Name = "ssh-admin" }
}

resource "aws_vpc_security_group_ingress_rule" "api" {
  for_each = toset([for p in var.puertos_api : tostring(p)])

  security_group_id = aws_security_group.aplicacion.id
  description       = "API publica en el puerto ${each.value}"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  cidr_ipv4         = "0.0.0.0/0"
  tags              = { Name = "api-${each.value}" }
}

# Salida: la máquina necesita descargar paquetes e imágenes (HTTP/HTTPS) y resolver DNS.
resource "aws_vpc_security_group_egress_rule" "aplicacion_https" {
  security_group_id = aws_security_group.aplicacion.id
  description       = "HTTPS saliente (imagenes de GHCR, paquetes)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "aplicacion_http" {
  security_group_id = aws_security_group.aplicacion.id
  description       = "HTTP saliente (repositorios de paquetes de Ubuntu)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

# (El DNS de la VPC, los metadatos y el reloj de AWS no pasan por los security groups.)

resource "aws_vpc_security_group_egress_rule" "aplicacion_a_mongo" {
  security_group_id            = aws_security_group.aplicacion.id
  description                  = "MongoDB en la capa de datos"
  ip_protocol                  = "tcp"
  from_port                    = 27017
  to_port                      = 27017
  referenced_security_group_id = aws_security_group.datos.id
}

resource "aws_vpc_security_group_egress_rule" "aplicacion_a_redis" {
  security_group_id            = aws_security_group.aplicacion.id
  description                  = "Redis en la capa de datos"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = aws_security_group.datos.id
}

# ---------- Security group de la capa de datos ----------
resource "aws_security_group" "datos" {
  name        = "${var.proyecto}-sg-datos"
  description = "MongoDB y Redis: solo accesibles desde la aplicacion"
  vpc_id      = aws_vpc.principal.id
  tags        = { Name = "${var.proyecto}-sg-datos" }
}

resource "aws_vpc_security_group_ingress_rule" "datos_mongo" {
  security_group_id            = aws_security_group.datos.id
  description                  = "MongoDB solo desde la aplicacion"
  ip_protocol                  = "tcp"
  from_port                    = 27017
  to_port                      = 27017
  referenced_security_group_id = aws_security_group.aplicacion.id
}

resource "aws_vpc_security_group_ingress_rule" "datos_redis" {
  security_group_id            = aws_security_group.datos.id
  description                  = "Redis solo desde la aplicacion"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = aws_security_group.aplicacion.id
}
