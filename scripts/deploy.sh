#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Roda NA VM. Atualiza UM serviço para uma tag, confirma que subiu e reverte
# sozinho se não subir.
#
# A reversão é o motivo de isto ser um script e não um comando solto no
# workflow: um deploy que falha e deixa o serviço morto é pior que não ter
# feito o deploy.
#
#   ./deploy.sh api 4f3a91c
# ---------------------------------------------------------------------------
set -euo pipefail

SERVICE="${1:?uso: deploy.sh <api|company|vendor> <tag>}"
TAG="${2:?uso: deploy.sh <api|company|vendor> <tag>}"

cd "$(dirname "$0")/.."
COMPOSE="docker compose -f docker-compose.prod.yml"
ENV_FILE=".env"

case "$SERVICE" in
  api)     TAG_VAR=API_TAG ;;
  company) TAG_VAR=COMPANY_TAG ;;
  vendor)  TAG_VAR=VENDOR_TAG ;;
  *) echo "serviço desconhecido: $SERVICE" >&2; exit 2 ;;
esac

PREVIOUS=$(grep "^${TAG_VAR}=" "$ENV_FILE" | cut -d= -f2- || true)
echo "→ $SERVICE: ${PREVIOUS:-<nenhuma>} → $TAG"

set_tag() {
  # Reescreve só a linha da tag, preservando o resto do .env intocado.
  sed -i "s|^${TAG_VAR}=.*|${TAG_VAR}=${1}|" "$ENV_FILE"
}

# Espera o serviço responder de verdade, não só o contêiner existir.
verify() {
  local deadline=$(( SECONDS + 120 ))
  while [ $SECONDS -lt $deadline ]; do
    if [ "$SERVICE" = "api" ]; then
      # A API tem healthcheck próprio (bate no /health e no banco).
      local state
      state=$($COMPOSE ps --format json api 2>/dev/null | head -1 \
        | grep -o '"Health":"[^"]*"' | cut -d'"' -f4 || true)
      [ "$state" = "healthy" ] && return 0
    else
      # Os fronts são nginx sem healthcheck: perguntamos de dentro da rede,
      # já que eles não publicam porta nenhuma na VM.
      if $COMPOSE exec -T caddy wget -q --spider "http://${SERVICE}/" 2>/dev/null; then
        return 0
      fi
    fi
    sleep 3
  done
  return 1
}

set_tag "$TAG"

if ! $COMPOSE pull "$SERVICE"; then
  echo "✖ falha ao puxar a imagem; nada foi alterado" >&2
  set_tag "$PREVIOUS"
  exit 1
fi

$COMPOSE up -d "$SERVICE"

if verify; then
  echo "✔ $SERVICE no ar na tag $TAG"
  # As imagens antigas enchem o boot volume em poucos deploys.
  docker image prune -af --filter "until=168h" >/dev/null 2>&1 || true
  exit 0
fi

echo "✖ $SERVICE não respondeu em 120s — revertendo para ${PREVIOUS:-<nenhuma>}" >&2
$COMPOSE logs --tail 40 "$SERVICE" >&2 || true

if [ -n "$PREVIOUS" ]; then
  set_tag "$PREVIOUS"
  $COMPOSE up -d "$SERVICE"
  verify && echo "↩ revertido para $PREVIOUS" >&2 || echo "✖ a reversão TAMBÉM falhou" >&2
fi
exit 1
