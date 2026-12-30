# Hito 4 · Despliegue continuo, auditoría del *Reconciler* y seguridad

Cada cambio que llega a `main` y supera el CI se despliega **solo** en AWS (`eu-north-1`, Estocolmo, UE). Antes de desplegar, el pipeline **audita** que la infraestructura real coincide con el código de Terraform; si alguien la ha modificado a mano (*drift*), el despliegue se **detiene**. GitHub Actions no guarda **ninguna clave de AWS**: cada job obtiene credenciales temporales de un rol IAM con los permisos justos para su tarea.

> En las trazas y capturas, la IP del administrador aparece como `<TU_IP>` y el ID de la cuenta de AWS como `<ID_CUENTA>`: se ocultan porque el repositorio es público.

## Índice
1. [Visión general del pipeline](#1-visión-general-del-pipeline)
2. [Workflow de despliegue continuo (`cd.yml`)](#2-workflow-de-despliegue-continuo-cdyml)
3. [Estrategia de actualización: *rolling update* con vuelta atrás](#3-estrategia-de-actualización-rolling-update-con-vuelta-atrás)
4. [Auditoría del *Reconciler* en el pipeline](#4-auditoría-del-reconciler-en-el-pipeline)
5. [Seguridad: OIDC, IAM de mínimo privilegio y GitHub Secrets](#5-seguridad-oidc-iam-de-mínimo-privilegio-y-github-secrets)
6. [Gobernanza y RGPD](#6-gobernanza-y-rgpd)
7. [Evidencias](#7-evidencias)
8. [Cómo reproducirlo](#8-cómo-reproducirlo)

## 1. Visión general del pipeline

```mermaid
flowchart LR
    PUSH([push a main]) --> CI
    subgraph CI["CI (ci.yml)"]
        L[Linters] --> IMG[Imágenes sha-xxxxxxx<br/>a GHCR]
        T[Pruebas] --> IMG
        TF[terraform validate]
    end
    CI -- "workflow_run: success" --> AUD
    subgraph CD["CD (cd.yml)"]
        AUD["auditoria<br/>rol auditor (solo lectura)<br/>terraform plan -detailed-exitcode<br/>+ comprobación RGPD"]
        AUD -- "0: sin drift" --> DEP["desplegar<br/>entorno produccion · rol desplegador<br/>SSH temporal + rolling update"]
        AUD -- "2: drift" --> STOP([⛔ despliegue detenido])
    end
    STOP -. "manual + aprobación" .-> REC["Reconciliar infraestructura<br/>(reconciliar.yml)<br/>entorno reconciliacion · rol reconciliador<br/>terraform apply"]
    REC -- "lanza el CD" --> AUD
    DEP --> EC2[(EC2 · eu-north-1)]
```

| Fichero | Función |
| :--- | :--- |
| [`.github/workflows/cd.yml`](../../.github/workflows/cd.yml) | Auditoría + despliegue. Se activa tras el CI en `main`, a mano (`workflow_dispatch`, también para volver a una versión concreta) y cada día a las 06:17 UTC (solo auditoría). |
| [`.github/workflows/reconciliar.yml`](../../.github/workflows/reconciliar.yml) | Fase de reconciliación: `terraform apply` manual, con aprobación obligatoria. |
| [`despliegue/desplegar.sh`](../../despliegue/desplegar.sh) | *Rolling update* con vuelta atrás automática; se ejecuta en la máquina. |
| [`despliegue/compose.prod.yaml`](../../despliegue/compose.prod.yaml) | Ajustes de producción sobre `compose.yaml`: solo imágenes de GHCR con etiqueta inmutable. |
| [`infra/acceso/`](../../infra/acceso) | Proveedor OIDC de GitHub y los tres roles IAM del CI. |

## 2. Workflow de despliegue continuo (`cd.yml`)

**Activación automática tras el CI.** El disparador `workflow_run` lanza el CD cuando el workflow `CI` termina en `main`. El primer job solo continúa si el CI acabó con éxito y procede de un `push` (no de una PR ni de una etiqueta):

```yaml
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
    branches: [main]
...
    if: >-
      github.event_name != 'workflow_run' ||
      (github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.event == 'push')
```

**Qué se despliega.** Exactamente las imágenes que el CI construyó para ese commit: `ghcr.io/jjtcugr/simracing-telemetry-{ingesta,busqueda,analisis}:sha-<7 primeros caracteres del commit>`. Antes de tocar la máquina, el job comprueba con `docker manifest inspect` que las tres existen en GHCR.

**Cómo llega a la máquina.** El job `desplegar`:
1. Obtiene credenciales temporales del rol **desplegador**, que solo puede añadir y quitar reglas en el *security group* de la aplicación.
2. Abre el puerto 22 **solo para la IP pública de ese runner** (`/32`), con una regla temporal.
3. Entra como el usuario `despliegue` con su propia clave (guardada en GitHub Secrets). La clave está restringida en la máquina con `restrict`: sin terminal interactiva, sin túneles ni reenvíos.
4. Copia `compose.yaml` y la carpeta `despliegue/`, y ejecuta `desplegar.sh <versión>`. El fichero `.env` con los secretos viaja por la **entrada estándar** del SSH: nunca se escribe en el disco del runner ni aparece en la línea de comandos.
5. Hace una **prueba de humo desde Internet**: `/health` de las dos APIs y comprobación de que la Ingesta rechaza (401) una petición sin token.
6. **Cierra siempre** la regla temporal (`if: always()`), aunque algún paso anterior haya fallado.

**Concurrencia.** CD y reconciliación comparten el grupo `produccion` con `cancel-in-progress: false`: nunca hay dos operaciones a la vez sobre la infraestructura, y ninguna se corta a medias.

**Despliegue manual y vuelta atrás.** Con `workflow_dispatch` se puede volver a desplegar `main` o indicar una versión anterior (`sha-xxxxxxx` o `X.Y.Z`): como las imágenes son inmutables, volver atrás es desplegar otra etiqueta.

## 3. Estrategia de actualización: *rolling update* con vuelta atrás

Al ser una única máquina con Docker Compose, la estrategia es una **actualización escalonada servicio a servicio con imágenes inmutables** ([`desplegar.sh`](../../despliegue/desplegar.sh)):

1. **Valida la etiqueta**: solo acepta `sha-xxxxxxx` o `X.Y.Z`, nunca `latest`.
2. **Descarga todas las imágenes antes de parar nada**: si falta alguna o GHCR no responde, el servicio sigue intacto.
3. Levanta (si hace falta) MongoDB y Redis y espera a que estén sanos. Sus datos están en el disco EBS, así que sobreviven a cualquier despliegue.
4. Actualiza **un servicio cada vez** (`analisis` → `ingesta` → `busqueda`) con `docker compose up -d --no-deps --wait`: solo pasa al siguiente cuando el `HEALTHCHECK` de la imagen nueva da OK. Mientras se sustituye uno, los demás siguen atendiendo.
5. Si un servicio no queda sano en 120 s, **vuelve atrás automáticamente**: restaura la versión anterior (guardada en el fichero `VERSION`) de los tres servicios y el job falla.
6. Limpia solo las imágenes **de este proyecto** que lleven más de 3 días sin usarse (filtro por la etiqueta OCI `org.opencontainers.image.source`).

[`compose.prod.yaml`](../../despliegue/compose.prod.yaml) se combina con el `compose.yaml` del Hito 2: elimina la sección `build` (en producción nunca se construye) y hace **obligatoria** la variable `TAG`.

**Prueba local de la estrategia** ([traza](trazas/00-prueba-local-rolling.txt)) (registro Docker local con tres versiones: `0.2.0`, `sha-9b67906` y una `sha-0000bad` con un *healthcheck* que siempre falla), con una petición a cada API cada ~0,3 s durante la actualización:

| Caso | Resultado |
| :--- | :--- |
| Primer despliegue (`0.2.0`) | Los 5 contenedores sanos; `.env` con permisos `600` |
| Actualización `0.2.0` → `sha-9b67906` | Cada API deja de responder **~1,5 s** mientras se sustituye su contenedor, y **nunca las dos a la vez** |
| Versión rota `sha-0000bad` | El primer servicio (`analisis`) no pasa el *healthcheck* → **vuelta atrás automática** a `sha-9b67906`; las APIs no llegan a tocarse; código de salida 1 |
| Etiqueta `latest` | Rechazada antes de hacer nada (código 2) |

**Otras medidas en la máquina** ([`arranque.sh.tftpl`](../../infra/modulos/computo/arranque.sh.tftpl)): los logs de Docker rotan (3 × 10 MB) y la instancia tiene `user_data_replace_on_change = true`. Si cambia su script de arranque, Terraform la **sustituye por una nueva** (reemplazo inmutable) en lugar de dejarla con una configuración distinta a la del código. Los datos no se pierden porque están en el disco EBS independiente.

## 4. Auditoría del *Reconciler* en el pipeline

El primer job del CD (`auditoria`) ejecuta la **fase de observación** del patrón *Reconciler* del Hito 3, ahora de forma automática:

```bash
terraform -chdir=infra plan -detailed-exitcode -lock-timeout=120s
```

| Código | Significado | Acción del pipeline |
| :---: | :--- | :--- |
| `0` | La infraestructura real coincide con el código | Continúa con el despliegue |
| `2` | Hay diferencias (*drift*) | **Detiene el despliegue**: el job falla y el resumen muestra el plan (con la IP y la cuenta ocultas) |
| `1` | Error | Falla |

La **fase de reconciliación** no es automática, por decisión de diseño: el CI de cada `push` solo tiene permisos de lectura. Para corregir la deriva se lanza a mano el workflow **Reconciliar infraestructura**. Se ejecuta en el entorno `reconciliacion`, que exige la **aprobación del administrador** antes de obtener las credenciales de escritura. Después hace `plan` + `apply` del plan revisado y vuelve a lanzar el CD.

Además, el CD se ejecuta **cada día** (`schedule`) solo con la auditoría, para detectar deriva aunque no haya cambios en el código.

## 5. Seguridad: OIDC, IAM de mínimo privilegio y GitHub Secrets

### 5.1 Sin claves permanentes de AWS (OIDC)

[`infra/acceso`](../../infra/acceso) registra GitHub como **proveedor de identidad OIDC** en AWS. En cada job, GitHub firma un token que identifica el repositorio, la rama o el entorno, y AWS lo canjea por credenciales que caducan en **1 hora**. No hay `AWS_ACCESS_KEY_ID` en ningún sitio: no hay nada que filtrar ni que rotar.

Esta raíz de Terraform la aplica **solo el administrador** desde su equipo: el CI no puede modificar sus propios permisos.

**Sujeto inmutable.** GitHub firma los tokens con un `sub` que incluye, además del nombre, los **identificadores numéricos** del propietario y del repositorio (`repo:jjtcUGR@344894916/simracing-telemetry@1450433405:...`). La primera ejecución del CD falló con `Not authorized to perform sts:AssumeRoleWithWebIdentity`, porque la política esperaba el formato antiguo (`repo:jjtcUGR/simracing-telemetry:...`). El prefijo real se consultó con `gh api repos/jjtcUGR/simracing-telemetry/actions/oidc/customization/sub` y se fijó en la variable `prefijo_sub_oidc`. Es más seguro: si el repositorio se borrase y alguien creara otro con el mismo nombre, tendría otro identificador y no podría asumir los roles.

### 5.2 Tres roles, uno por tarea

| Rol | Quién puede asumirlo (condición `sub` del token) | Permisos |
| :--- | :--- | :--- |
| `simracing-telemetry-gha-auditor` | `repo:jjtcUGR@344894916/simracing-telemetry@1450433405:ref:refs/heads/main` | `ec2:Describe*` **solo en `eu-north-1`**; leer el estado en S3 y crear/borrar su fichero de bloqueo |
| `simracing-telemetry-gha-desplegador` | `…:environment:produccion` | `ec2:AuthorizeSecurityGroupIngress` y `RevokeSecurityGroupIngress` **solo sobre el *security group* con etiqueta `Name=simracing-telemetry-sg-aplicacion`**. Nada más |
| `simracing-telemetry-gha-reconciliador` | `…:environment:reconciliacion` (con aprobación) | `ec2:*` **solo en `eu-north-1`**, con un *Deny* explícito para lanzar instancias que no sean `t3.micro`/`t3.small` (freno de costes); leer y escribir el estado |

Ningún rol tiene permisos sobre IAM, otras regiones u otros servicios. Una PR o una rama distinta de `main` no puede asumir ninguno.

### 5.3 Secretos

| Dónde | Secreto | Uso |
| :--- | :--- | :--- |
| Repositorio | `AWS_ACCOUNT_ID` | Construir los ARN de los roles y el nombre del bucket del estado |
| Repositorio | `TF_VAR_SSH_CIDR_PERMITIDO`, `TF_VAR_CLAVE_PUBLICA_SSH`, `TF_VAR_CLAVE_PUBLICA_DESPLIEGUE` | Variables de Terraform que no están en git (deben coincidir con el `terraform.tfvars` del administrador) |
| Entorno `produccion` | `SSH_CLAVE_DESPLIEGUE` | Clave privada del usuario `despliegue`. Se generó para esto y **solo existe en GitHub Secrets** |
| Entorno `produccion` | `MONGO_PASSWORD`, `REDIS_PASSWORD`, `API_TOKENS`, `SALT_SEUDONIMO` | El `.env` de producción, generado al azar (`openssl rand`) |

Los secretos del entorno `produccion` solo los recibe el job que se ejecuta en ese entorno, y el entorno solo admite la rama `main` ([captura](capturas/06-github-secrets.png)). GitHub sustituye por `***` cualquier aparición del valor de un secreto en los logs, y además los resúmenes de los jobs ocultan la IP del administrador y el ID de la cuenta.

> **Ajuste tras el primer despliegue.** En un principio el usuario de MongoDB también era un secreto. Como su valor es una palabra corriente (`simracing`), GitHub la enmascaraba en todos los logs (`***-telemetry`), lo que los ensuciaba y además dejaba adivinar el valor. Un nombre de usuario no es una credencial, así que pasó a ser un valor fijo del workflow, como `MONGO_DB`; la contraseña sigue siendo secreta.

| Entorno | Protecciones |
| :--- | :--- |
| `produccion` | Solo la rama `main`. Sin revisores, porque el despliegue continuo es automático |
| `reconciliacion` | Solo la rama `main` y **revisor obligatorio** (`jjtcUGR`) ([captura](capturas/07-entorno-reconciliacion.png)) |

### 5.4 Modelo de responsabilidad compartida

| AWS (seguridad **de** la nube) | Proyecto (seguridad **en** la nube) |
| :--- | :--- |
| Centros de datos, hardware, hipervisor, red física | Sistema operativo de la instancia (Ubuntu LTS) y Docker |
| Servicios IAM, STS, EC2, EBS y S3 | Reglas de los *security groups*, SSH solo desde la IP del administrador o el runner del momento |
| Cifrado de EBS y S3 disponible | Activarlo (discos y estado cifrados), IMDSv2 obligatorio |
| Proveedor OIDC | Restringir la confianza al repositorio y contexto exactos; roles de mínimo privilegio |
| — | Secretos de la aplicación, contenedores sin root y de solo lectura, *healthchecks* |

## 6. Gobernanza y RGPD

Toda la infraestructura y todos los datos personales están en la **Unión Europea**, en la región **`eu-north-1` (Estocolmo, Suecia)**. Se garantiza en cuatro niveles:

1. **Código**: la variable `region` de Terraform rechaza cualquier región que no empiece por `eu-` ([`variables.tf`](../../infra/variables.tf)).
2. **Permisos**: los roles del CI solo pueden actuar en `eu-north-1` (condición `aws:RequestedRegion`). La cuenta de AWS, además, solo admite esta región: en otras responde `UnauthorizedOperation`.
3. **Pipeline**: en cada ejecución, el CD **consulta a AWS** dónde están realmente la máquina y el disco de datos, y si el disco está cifrado. Falla si algo no está en la UE.
4. **Datos**: MongoDB y Redis guardan sus datos en el disco EBS **cifrado** de `eu-north-1a`, y el estado de Terraform está en un bucket S3 cifrado de `eu-north-1`. Los pilotos se identifican con un **seudónimo** (hash con sal del token), nunca con datos directos.

GitHub (código, imágenes y ejecución del CI) no almacena ni procesa datos personales de los pilotos: solo código, imágenes de contenedores y credenciales técnicas.

## 7. Evidencias

Ciclo completo ejecutado el 30/12/2026 sobre la infraestructura real ([trazas](trazas/)).

### 7.1 Infraestructura y roles

* La infraestructura principal (24 recursos) y los roles del CI (7 recursos: proveedor OIDC, 3 roles y 3 políticas) se aplicaron desde el equipo del administrador. [Traza de los roles IAM](trazas/01-roles-iam.txt): políticas de confianza con el `sub` exacto, permisos y ninguna política gestionada adjunta.
* La máquina arranca con el usuario `despliegue` (grupo `docker`), `/srv/datos/app` en el disco de datos y rotación de logs. La clave de despliegue **no da terminal interactiva** (`PTY allocation request failed`).

### 7.2 Despliegue automático tras el CI

El *merge* de la PR #21 lanzó el CI en `main` y, al terminar, el CD ([traza](trazas/02-cd-primer-despliegue.txt)):

```
auditoria   No changes. Your infrastructure matches the configuration.        → sin drift
            Máquina eu-north-1a · disco eu-north-1a · cifrado True             → RGPD
desplegar   ✔ ingesta:sha-04c26ec  ✔ busqueda:sha-04c26ec  ✔ analisis:sha-04c26ec
            Regla temporal sgr-01cc68ce5f237c1d8 abierta para 3.41.210.134/32  (IP del runner)
            ==> Actualizando analisis / ingesta / busqueda (cada uno, Healthy)
            ==> Desplegada la versión sha-04c26ec
            {"status":"ok","service":"ingesta",...}  {"status":"ok","service":"busqueda",...}  401 sin token
            Regla sgr-01cc68ce5f237c1d8 eliminada
```

Prueba funcional desde fuera con un token de producción: 3 sesiones enviadas con [`tools/simulador.py`](../../tools/simulador.py) (respuesta `202`). Segundos después, la Búsqueda devuelve la sesión con `estado: procesada` y su análisis: la cadena completa Ingesta → Redis → worker → MongoDB → Búsqueda funciona en la nube.

### 7.3 *Drift* en el pipeline: observación, bloqueo y reconciliación

1. **Inducción** ([traza](trazas/03-induccion-drift.txt)): como en el Hito 3, se abre a mano la regla SSH a todo Internet con la CLI de AWS, fuera de Terraform, y se lanza un despliegue.
2. **El CD detecta la deriva y se detiene** ([traza](trazas/04-cd-drift-detectado.txt)). El plan identifica la regla exacta, el job `desplegar` queda *skipped* y la IP real aparece como `***` porque es un secreto:

   ```
   # module.red.aws_vpc_security_group_ingress_rule.ssh_admin will be updated in-place
     ~ cidr_ipv4   = "0.0.0.0/0" -> "***"
     ~ description = "cambio manual (drift)" -> "SSH solo desde la IP del administrador"
   Plan: 0 to add, 1 to change, 0 to destroy.
   ##[error]La infraestructura no coincide con el código; no se despliega.
   ```

   ![Drift bloquea el despliegue](capturas/01-drift-bloquea-despliegue.png)

3. **Reconciliación con aprobación** ([traza](trazas/05-reconciliacion.txt)). El workflow queda en espera hasta que el administrador lo aprueba; solo entonces obtiene credenciales del rol reconciliador:

   | Esperando revisión | Aprobación |
   | :---: | :---: |
   | ![Pendiente](capturas/02-reconciliacion-pendiente-aprobacion.png) | ![Aprobación](capturas/03-aprobacion.png) |

   ```
   module.red.aws_vpc_security_group_ingress_rule.ssh_admin: Modifications complete after 1s
   Apply complete! Resources: 0 added, 1 changed, 0 destroyed.
   ```

   ![Reconciliación aplicada](capturas/04-reconciliacion-aplicada.png)

4. **Vuelta al estado deseado** ([traza](trazas/06-cd-tras-reconciliar.txt)). La reconciliación lanza el CD (`github-actions[bot]`): auditoría **sin drift** y despliegue correcto. Como la versión no había cambiado, los contenedores **no se reiniciaron**: el despliegue es idempotente.

   | CD tras reconciliar | RGPD y versión desplegada |
   | :---: | :---: |
   | ![CD verde](capturas/05a-cd-tras-reconciliar.png) | ![RGPD](capturas/05b-cd-rgpd-y-version.png) |

### 7.4 *Rolling update* real en producción

Al hacer *merge* de la PR #22 (versión `0.4.0`), el CD actualizó producción de `sha-04c26ec` a `sha-d1ce9c9`. Durante todo el CI y el CD, una sonda externa consultó `/health` de cada API cada ~0,4 s ([traza](trazas/08-rolling-en-produccion.txt)):

| API | Respuestas 200 | Sin respuesta | Corte |
| :--- | ---: | ---: | :--- |
| Ingesta (8001) | 684 | 5 | ~2 s (14:08:28,9 → 14:08:30,5) |
| Búsqueda (8002) | 684 | 5 | ~2 s (14:08:35,3 → 14:08:36,9) |

Cada API dejó de responder unos 2 segundos mientras se sustituía su contenedor, **nunca las dos a la vez**, y sin ninguna intervención manual. Tras el despliegue, `/openapi.json` informa de la versión `0.4.0`.

### 7.5 Estado final

[Traza](trazas/07-verificacion-final.txt): las dos APIs responden desde Internet con MongoDB y Redis `ok`. La Ingesta rechaza peticiones sin token. El *security group* vuelve a tener solo sus 3 reglas de entrada (SSH a `<TU_IP>/32`, 8001 y 8002), sin ninguna regla temporal. En la máquina, `VERSION` indica la versión desplegada y `.env` solo lo puede leer el usuario `despliegue` (`-rw-------`).

![API en vivo](capturas/08-api-en-vivo.png)

## 8. Cómo reproducirlo

```bash
# 1. Una sola vez, como administrador (credenciales temporales: aws login)
cd infra/bootstrap && terraform init && terraform apply           # bucket del estado (Hito 3)
cd ../acceso && terraform init -backend-config=../backend.hcl && terraform apply   # OIDC + roles
cd .. && terraform init -backend-config=backend.hcl && terraform apply             # infraestructura

# 2. Clave de despliegue: la pública a terraform.tfvars, la privada solo a GitHub Secrets
ssh-keygen -t ed25519 -N "" -C despliegue-gha -f despliegue
gh secret set SSH_CLAVE_DESPLIEGUE --env produccion < despliegue && shred -u despliegue

# 3. Secretos y entornos (sección 5.3): AWS_ACCOUNT_ID, TF_VAR_*, y en "produccion" las
#    contraseñas y tokens. Entornos "produccion" (rama main) y "reconciliacion" (rama main + revisor).

# 4. A partir de aquí todo es automático: cada push a main → CI → CD.
gh workflow run cd.yml                                   # despliegue manual de main
gh workflow run cd.yml -f version=sha-04c26ec            # volver a una versión concreta
gh workflow run reconciliar.yml                          # corregir drift (pide aprobación)
```

**Coste.** La máquina queda encendida para el Hito 5 (endpoint público): unos 0,027 $/h (EC2 `t3.small` + IPv4 pública), es decir, ~20 $/mes, cubiertos por los créditos del plan gratuito de AWS. El CI/CD y los roles IAM no tienen coste.
