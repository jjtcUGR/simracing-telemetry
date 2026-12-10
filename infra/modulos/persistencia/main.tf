# Capa de persistencia: disco EBS independiente para los datos de MongoDB y Redis.
# Vive aparte de la máquina: si se recrea la instancia, el disco (y los datos) se conservan.

resource "aws_ebs_volume" "datos" {
  availability_zone = var.zona
  size              = var.tamano_gb
  type              = "gp3"
  encrypted         = true
  tags              = { Name = "${var.proyecto}-datos" }
}
