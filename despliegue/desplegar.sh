#!/usr/bin/env bash
# Despliegue con actualización escalonada (rolling update) y vuelta atrás automática.
# Se ejecuta EN LA MÁQUINA, lanzado por el pipeline de CD:
#
#   printf '%s\n' "MONGO_PASSWORD=..." ... | ssh despliegue@<ip> /srv/datos/app/despliegue/desplegar.sh sha-1a2b3c4
#
# El fichero .env (con los secretos) llega por la entrada estándar: nunca pasa por la línea de
# comandos (visible con "ps") ni por el repositorio.
set -euo pipefail

NUEVA="${1:?Uso: desplegar.sh <etiqueta-de-imagen>}"
if [[ ! "$NUEVA" =~ ^(sha-[0-9a-f]{7}|[0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "Etiqueta no válida: $NUEVA (se espera sha-xxxxxxx o X.Y.Z)" >&2
  exit 2
fi

cd "$(dirname "$0")/.."
COMPOSE=(docker compose -f compose.yaml -f despliegue/compose.prod.yaml)
APLICACION=(analisis ingesta busqueda) # el worker primero: no tiene puertos públicos

# 1. Secretos: solo legibles por el usuario despliegue
umask 077
cat > .env

ANTERIOR="$(cat VERSION 2>/dev/null || true)"
echo "==> Versión actual: ${ANTERIOR:-ninguna} · versión nueva: $NUEVA"

# 2. Descargar TODAS las imágenes antes de tocar nada: si falta alguna, el servicio no se interrumpe
export TAG="$NUEVA"
"${COMPOSE[@]}" pull --quiet

# 3. Capa de datos (solo se recrea si cambia su definición; sus datos están en el disco EBS)
"${COMPOSE[@]}" up -d --wait --wait-timeout 120 mongo redis

volver_atras() {
  echo "==> $1 no está sano con $NUEVA: vuelta atrás" >&2
  "${COMPOSE[@]}" logs --tail 30 "$1" >&2 || true
  if [[ -n "$ANTERIOR" ]]; then
    TAG="$ANTERIOR" "${COMPOSE[@]}" up -d --no-deps --wait --wait-timeout 120 "${APLICACION[@]}"
    echo "==> Restaurada la versión $ANTERIOR" >&2
  fi
  exit 1
}

# 4. Rolling update: un servicio cada vez, y solo se pasa al siguiente cuando el healthcheck de su
#    imagen da OK. Mientras se sustituye uno, los demás siguen atendiendo.
for servicio in "${APLICACION[@]}"; do
  echo "==> Actualizando $servicio"
  "${COMPOSE[@]}" up -d --no-deps --wait --wait-timeout 120 "$servicio" || volver_atras "$servicio"
done

echo "$NUEVA" > VERSION
"${COMPOSE[@]}" ps

# 5. Limpieza: imágenes DE ESTE PROYECTO sin usar y de más de 3 días (si hiciera falta volver a
#    una de ellas, se descarga otra vez de GHCR). Las de MongoDB y Redis no se tocan.
docker image prune --all --force --filter "until=72h" \
  --filter "label=org.opencontainers.image.source=https://github.com/jjtcUGR/simracing-telemetry" > /dev/null
echo "==> Desplegada la versión $NUEVA"
