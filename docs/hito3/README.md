# Hito 3 · Infraestructura como código con Terraform y patrón *Reconciler*

La infraestructura del proyecto se define de forma **declarativa** en [`infra/`](../../infra) y se despliega en **AWS**, región **`eu-north-1` (Estocolmo, UE)**, con los créditos del plan gratuito de AWS.

> En las trazas y capturas, la IP del administrador aparece como `<TU_IP>` y el ID de la cuenta de AWS como `<ID_CUENTA>`: se ocultan porque el repositorio es público.

## Índice
1. [Arquitectura desplegada](#1-arquitectura-desplegada)
2. [Código Terraform](#2-código-terraform)
3. [Estado remoto y gestión de secretos](#3-estado-remoto-y-gestión-de-secretos)
4. [Cómo desplegarlo](#4-cómo-desplegarlo)
5. [Experimento del patrón *Reconciler*](#5-experimento-del-patrón-reconciler)
6. [Verificación de apagado (*teardown*)](#6-verificación-de-apagado-teardown)
7. [Coste](#7-coste)

## 1. Arquitectura desplegada

```mermaid
flowchart TB
    Internet((Internet))
    subgraph VPC["VPC 10.20.0.0/16 · eu-north-1"]
        IGW[Internet Gateway]
        subgraph PUB["Subred pública 10.20.1.0/24 · ruta 0.0.0.0/0 → IGW"]
            EC2["EC2 t3.small · Ubuntu 24.04<br/>Docker + Compose<br/>sg-aplicacion"]
        end
        subgraph PRIV["Subred privada 10.20.2.0/24 · solo ruta local"]
            SGD["sg-datos<br/>(MongoDB y Redis solo desde sg-aplicacion)"]
        end
    end
    EBS[("EBS gp3 20 GB cifrado<br/>/srv/datos")]
    S3[("S3 · estado de Terraform<br/>versionado, cifrado, bloqueo")]
    Internet -- "8001, 8002 · SSH solo desde la IP del admin" --> IGW --> EC2
    EC2 --- EBS
```

| Capa | Recursos | Decisiones |
| :--- | :--- | :--- |
| **Red** ([`modulos/red`](../../infra/modulos/red)) | VPC, Internet Gateway, subred pública y privada, una tabla de rutas para cada una, 2 *security groups* | La subred privada solo tiene la ruta local de la VPC: no entra ni sale tráfico de Internet. Cada regla de los *security groups* es un recurso propio (`aws_vpc_security_group_*_rule`), lo que permite a Terraform detectar con precisión cualquier cambio manual. |
| **Cómputo** ([`modulos/computo`](../../infra/modulos/computo)) | Instancia EC2 `t3.small` (2 vCPU, 2 GB), par de claves SSH | Ubuntu 24.04 LTS oficial de Canonical. El script de primer arranque ([`arranque.sh.tftpl`](../../infra/modulos/computo/arranque.sh.tftpl)) monta el disco de datos e instala Docker y Compose. x86_64 porque las imágenes de GHCR son `amd64`. |
| **Persistencia** ([`modulos/persistencia`](../../infra/modulos/persistencia)) | Volumen **EBS gp3 de 20 GB**, cifrado | Es independiente de la máquina: si la instancia se recrea, los datos se conservan. Docker usa `/srv/datos/docker` como directorio raíz, así que las imágenes y los volúmenes de MongoDB y Redis viven en este disco. |
| **Estado remoto** ([`bootstrap`](../../infra/bootstrap)) | Bucket S3 | Versionado, cifrado (AES-256), acceso público bloqueado y bloqueo nativo del estado. |

### Seguridad (mínimo privilegio)

| *Security group* | Entrada | Salida |
| :--- | :--- | :--- |
| `sg-aplicacion` | 22/tcp **solo desde la IP del administrador** (`/32`); 8001 y 8002/tcp desde Internet (APIs públicas) | 80 y 443/tcp (paquetes e imágenes), 27017 y 6379/tcp **solo hacia `sg-datos`** |
| `sg-datos` | 27017 (MongoDB) y 6379 (Redis) **solo desde `sg-aplicacion`** | ninguna |

Otras medidas:
- **IMDSv2 obligatorio** en la instancia (metadatos con token, que protege frente a ataques SSRF).
- **Discos cifrados.**
- **Créditos de CPU `standard`**, para que la instancia nunca genere cargos por uso de CPU.
- **La variable `ssh_cidr_permitido` rechaza `0.0.0.0/0`**: abrir SSH a Internet ni siquiera es posible desde el código.

**Sobre la subred privada.** Se crea con su tabla de rutas y su *security group*, pero sin instancias. Para que una máquina en ella pudiera descargar imágenes de contenedores haría falta una *NAT Gateway* (unos 35 $ al mes), lo que no cabe en el presupuesto del plan gratuito. La capa de datos queda preparada para separarse en un hito posterior; mientras tanto, la persistencia se garantiza con el disco EBS independiente.

## 2. Código Terraform

```
infra/
├── providers.tf          # versiones de Terraform y del proveedor AWS, backend S3, etiquetas comunes
├── variables.tf          # parámetros con validaciones (región en la UE, SSH nunca abierto a todos)
├── main.tf               # compone los tres módulos
├── outputs.tf            # IP pública, comando SSH, IDs de los recursos
├── terraform.tfvars.example
├── backend.hcl.example
├── bootstrap/main.tf     # crea una sola vez el bucket del estado remoto (estado local)
└── modulos/
    ├── red/              # VPC, subredes, rutas, security groups
    ├── computo/          # EC2, clave SSH, script de arranque, conexión del disco
    └── persistencia/     # volumen EBS de datos
```

Cada módulo tiene sus propios `main.tf`, `variables.tf` y `outputs.tf`. El fichero `.terraform.lock.hcl` se versiona para fijar la versión exacta del proveedor.

## 3. Estado remoto y gestión de secretos

- **Backend remoto.** El estado se guarda en S3 (`backend "s3"` en [`providers.tf`](../../infra/providers.tf)) con `use_lockfile = true`: Terraform crea un fichero de bloqueo junto al estado y una segunda ejecución simultánea espera o falla, en vez de corromperlo. No hace falta DynamoDB (bloqueo nativo de S3, Terraform ≥ 1.10). El bucket se crea con [`infra/bootstrap`](../../infra/bootstrap), que es el único estado local.
- **El nombre del bucket** (incluye el ID de la cuenta) se pasa en `backend.hcl`, que **no se versiona**. Se versiona [`backend.hcl.example`](../../infra/backend.hcl.example).
- **Variables con datos personales** (IP del administrador y clave pública SSH): se declaran en [`variables.tf`](../../infra/variables.tf) **sin valor por defecto** y se dan en `terraform.tfvars`, excluido de git (`*.tfvars` en [`.gitignore`](../../.gitignore)). Se versiona [`terraform.tfvars.example`](../../infra/terraform.tfvars.example).
- **Credenciales de AWS.** No hay claves de acceso guardadas en ningún fichero: se usa `aws login`, que entrega a la CLI y a Terraform credenciales **temporales** de la sesión de la consola.
- **Excluidos de git:** `*.tfstate`, `.terraform/`, `*.tfplan`, `*.tfvars` y `infra/backend.hcl`.

## 4. Cómo desplegarlo

Requisitos: Terraform ≥ 1.10 y la CLI de AWS ≥ 2.32 (para `aws login`).

```bash
aws login --region eu-north-1

# 1. Una sola vez: bucket del estado remoto
cd infra/bootstrap && terraform init && terraform apply
terraform output bucket_estado          # → ponerlo en infra/backend.hcl

# 2. Infraestructura
cd .. && cp backend.hcl.example backend.hcl && cp terraform.tfvars.example terraform.tfvars   # y rellenarlos
terraform init -backend-config=backend.hcl
terraform plan -out=hito3.tfplan
terraform apply hito3.tfplan

# 3. Al terminar, para no gastar
terraform destroy
```

## 5. Experimento del patrón *Reconciler*

El patrón *Reconciler* compara continuamente el **estado deseado** (declarado en el código) con el **estado real** (observado en la nube) y actúa para que coincidan. Terraform lo aplica en cada `plan` y `apply`.

### 5.1 Estado deseado

`terraform apply` crea los 24 recursos ([traza del plan](trazas/01-plan-inicial.txt), [traza del apply](trazas/02-apply-inicial.txt)):

```
Apply complete! Resources: 24 added, 0 changed, 0 destroyed.
```

Comprobación dentro de la máquina ([traza](trazas/03-verificacion-maquina.txt)): el arranque ha terminado, el disco de datos de 20 GB está montado en `/srv/datos`, Docker 29.1 y Compose 2.40 están instalados con su directorio raíz en el disco de datos, y `hello-world` se ejecuta correctamente.

| Instancia en ejecución | *Security group*: SSH solo desde `<TU_IP>/32` |
| :---: | :---: |
| ![Instancia](capturas/01-estado-deseado-instancia.png) | ![Reglas de entrada](capturas/02-estado-deseado-reglas-entrada.png) |
| **Subredes pública y privada** | **Disco EBS de datos (20 GiB)** |
| ![Subredes](capturas/03-estado-deseado-subredes.png) | ![Volúmenes](capturas/04-estado-deseado-disco-datos.png) |

### 5.2 Inducción del *drift*

Se modifica **a mano, fuera de Terraform**, la regla SSH del *security group* para abrirla a todo Internet. El enunciado permite hacerlo desde la consola web o desde la CLI del proveedor; se hizo con la CLI de AWS para dejar traza exacta del cambio ([traza completa](trazas/04-induccion-drift.txt)):

```
$ aws ec2 modify-security-group-rules --group-id sg-094f633902d60df8c --security-group-rules \
    'SecurityGroupRuleId=sgr-0e04871953d9d051e,SecurityGroupRule={IpProtocol=tcp,FromPort=22,ToPort=22,CidrIpv4=0.0.0.0/0,Description="cambio manual (drift)"}'
```

La consola web de AWS refleja el cambio: el puerto 22 queda abierto a `0.0.0.0/0`.

| Reglas de entrada | Origen de la regla SSH |
| :---: | :---: |
| ![Drift](capturas/05a-drift-reglas-entrada.png) | ![SSH abierto](capturas/05b-drift-ssh-abierto.png) |

### 5.3 Fase de observación

`terraform plan` consulta el estado real en AWS, lo compara con el código e identifica la discrepancia exacta: una sola regla y los dos campos alterados ([traza](trazas/05-observacion-plan.txt)):

```
  # module.red.aws_vpc_security_group_ingress_rule.ssh_admin will be updated in-place
  ~ resource "aws_vpc_security_group_ingress_rule" "ssh_admin" {
      ~ cidr_ipv4              = "0.0.0.0/0" -> "<TU_IP>/32"
      ~ description            = "cambio manual (drift)" -> "SSH solo desde la IP del administrador"
        id                     = "sgr-0e04871953d9d051e"
        tags                   = {
            "Name" = "ssh-admin"
        }
        # (8 unchanged attributes hidden)
    }

Plan: 0 to add, 1 to change, 0 to destroy.
(código de salida: 2 → 0 = sin cambios, 2 = hay deriva)
```

Con `-detailed-exitcode`, Terraform devuelve **2** cuando hay diferencias. Es la señal que usará el pipeline de CD del Hito 4 para detener un despliegue si la infraestructura ha derivado.

### 5.4 Fase de reconciliación

`terraform apply` corrige la infraestructura real devolviéndola al estado del código. Un `plan` posterior confirma que ya no hay deriva ([traza](trazas/06-reconciliacion-apply.txt)):

```
Apply complete! Resources: 0 added, 1 changed, 0 destroyed.

$ terraform plan -detailed-exitcode
No changes. Your infrastructure matches the configuration.
(código de salida: 0 → 0 = sin cambios, infraestructura igual al código)
```

![SSH reconciliado](capturas/06-reconciliado-ssh-cerrado.png)

## 6. Verificación de apagado (*teardown*)

`terraform destroy` elimina los 24 recursos. Además, se comprobó de forma independiente con la CLI de AWS que no queda ningún recurso del proyecto ([traza completa](trazas/07-destroy.txt)):

```
Destroy complete! Resources: 24 destroyed.

$ aws ec2 describe-instances --filters Name=tag:Proyecto,Values=simracing-telemetry
|  terminated |  i-028909561e0f37862  |
volumenes restantes: 0
VPCs restantes: 0
security groups restantes: 0
IPs elasticas: 0
recursos en el estado: 0
```

Solo se conserva, a propósito, el **bucket S3 del estado remoto** (creado por el *bootstrap*): ocupa unos pocos KB, cuesta céntimos al mes y se reutiliza en el Hito 4.

## 7. Coste

| Recurso | Precio aproximado en `eu-north-1` |
| :--- | :--- |
| EC2 `t3.small` | ~0,022 $/h |
| IPv4 pública | ~0,005 $/h |
| EBS gp3 (20 GB + 10 GB de sistema) | ~0,08 $/GB-mes |
| S3 (estado) | céntimos al mes |

Encendida 24 horas, la infraestructura costaría unos 21 $ al mes. Como se crea para trabajar y se destruye después (`terraform destroy`), el coste real del hito ha sido de **céntimos**, cubiertos por los créditos del plan gratuito de AWS, que **nunca genera cargos** mientras la cuenta permanezca en él.
