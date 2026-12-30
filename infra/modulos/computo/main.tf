# Capa de cómputo: una instancia EC2 con Docker, en la subred pública.

# Ubuntu 24.04 LTS oficial (cuenta de Canonical), arquitectura x86_64.
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_key_pair" "admin" {
  key_name   = "${var.proyecto}-admin"
  public_key = var.clave_publica_ssh
}

resource "aws_instance" "aplicacion" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.tipo_instancia
  subnet_id                   = var.subred_id
  vpc_security_group_ids      = var.security_group_ids
  key_name                    = aws_key_pair.admin.key_name
  associate_public_ip_address = true

  # Script del primer arranque: monta el disco de datos, instala Docker y crea el usuario de despliegue.
  user_data = templatefile("${path.module}/arranque.sh.tftpl", {
    volumen_id               = replace(var.volumen_datos_id, "-", "")
    clave_publica_despliegue = var.clave_publica_despliegue
  })

  # El script solo se ejecuta en el primer arranque: si cambia, la máquina se sustituye por una nueva
  # (reemplazo inmutable) en lugar de quedarse con una configuración que no coincide con el código.
  user_data_replace_on_change = true

  # Créditos de CPU "standard": la instancia nunca genera cargos extra por uso de CPU.
  credit_specification {
    cpu_credits = "standard"
  }

  # Solo IMDSv2 (metadatos con token): protege frente a ataques SSRF.
  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  root_block_device {
    volume_size = 10
    volume_type = "gp3"
    encrypted   = true
  }

  tags = { Name = "${var.proyecto}-aplicacion" }

  lifecycle {
    # Canonical publica AMIs nuevas cada pocos días: no queremos recrear la máquina por eso.
    ignore_changes = [ami]
  }
}

resource "aws_volume_attachment" "datos" {
  device_name = "/dev/sdf"
  volume_id   = var.volumen_datos_id
  instance_id = aws_instance.aplicacion.id
}
