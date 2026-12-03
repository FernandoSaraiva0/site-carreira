#!/usr/bin/env bash
# Compacta logs antigos e apaga os que passaram da retenção.
# Uso: LOG_DIR=/var/log/minha-app ./rotate-logs.sh [dias_para_compactar] [dias_para_apagar]
# Agendar no cron:  0 3 * * *  /opt/scripts/rotate-logs.sh >/dev/null 2>&1
set -euo pipefail

LOG_DIR="${LOG_DIR:?defina LOG_DIR}"
COMPRESS_AFTER="${1:-3}"     # dias sem modificação para compactar
DELETE_AFTER="${2:-30}"      # dias para apagar os compactados
SCRIPT_LOG="${SCRIPT_LOG:-/var/log/rotate-logs-$(date +%F).log}"

log() { printf '%s | %s\n' "$(date '+%F %T')" "$*" >> "$SCRIPT_LOG"; }

[[ -d "$LOG_DIR" && -r "$LOG_DIR" ]] || { echo "Erro: $LOG_DIR inexistente ou ilegível" >&2; exit 1; }

before=$(du -sk "$LOG_DIR" | cut -f1)

# 1) compacta *.log parados há mais de N dias (ignora os já compactados)
while IFS= read -r -d '' f; do
  if gzip -9 -- "$f"; then log "compactado: $f"; else log "FALHA ao compactar: $f"; fi
done < <(find "$LOG_DIR" -type f -name '*.log' -mtime +"$COMPRESS_AFTER" -print0)

# 2) apaga compactados que passaram da retenção
while IFS= read -r -d '' f; do
  if rm -f -- "$f"; then log "removido: $f"; else log "FALHA ao remover: $f"; fi
done < <(find "$LOG_DIR" -type f -name '*.log.gz' -mtime +"$DELETE_AFTER" -print0)

after=$(du -sk "$LOG_DIR" | cut -f1)
log "uso de $LOG_DIR: ${before}K -> ${after}K"
echo "Concluído. Detalhes em $SCRIPT_LOG (${before}K -> ${after}K)"
