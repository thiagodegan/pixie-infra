#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Dump do Postgres. Roda NA VM, por cron.
#
# Não existe Postgres gerenciado no always free: o banco vive num volume desta
# VM. Sem isto, perder a instância perde todo o histórico de recebimentos.
#
#   crontab -e
#   0 3 * * * /home/ubuntu/pixie/scripts/backup-db.sh >> /home/ubuntu/backup.log 2>&1
# ---------------------------------------------------------------------------
set -euo pipefail

cd "$(dirname "$0")/.."
DEST="${BACKUP_DIR:-$HOME/backups}"
KEEP_DAYS="${KEEP_DAYS:-14}"
STAMP=$(date +%Y%m%d-%H%M)

mkdir -p "$DEST"
set -a; . ./.env; set +a

FILE="$DEST/pixie-$STAMP.sql.gz"
docker compose -f docker-compose.prod.yml exec -T db \
  pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists \
  | gzip > "$FILE"

# Um dump truncado é pior que nenhum: dá falsa segurança até a hora de restaurar.
if ! gzip -t "$FILE" 2>/dev/null || [ ! -s "$FILE" ]; then
  echo "✖ dump inválido, removendo: $FILE" >&2
  rm -f "$FILE"
  exit 1
fi

find "$DEST" -name 'pixie-*.sql.gz' -mtime "+$KEEP_DAYS" -delete
echo "✔ $(date '+%d/%m %H:%M') $FILE ($(du -h "$FILE" | cut -f1))"

# Backup no mesmo disco não protege contra perder a instância. Se tiver a CLI
# da OCI configurada, mande para o Object Storage (20 GB no always free):
#   oci os object put --bucket-name pixie-backups --file "$FILE" --force
