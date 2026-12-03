#!/usr/bin/env bash
# Monitora um host com intervalo adaptativo: calmo quando está no ar, mais frequente
# quando cai (para detectar a volta logo). Registra só as mudanças de estado.
# Uso: ./ping-monitor.sh <host> [log]
set -uo pipefail

HOST="${1:?uso: $0 <host> [log]}"
LOG_FILE="${2:-/var/log/ping-monitor.log}"
INTERVAL_UP="${INTERVAL_UP:-1800}"     # segundos entre checks com o host no ar
INTERVAL_DOWN="${INTERVAL_DOWN:-300}"  # segundos entre checks com o host fora do ar

state="unknown"
while true; do
  if ping -c 3 -W 2 "$HOST" >/dev/null 2>&1; then new="up"; wait="$INTERVAL_UP"
  else new="down"; wait="$INTERVAL_DOWN"; fi

  if [[ "$new" != "$state" ]]; then
    printf '%s | %s está %s (antes: %s)\n' "$(date '+%F %T')" "$HOST" "$new" "$state" >> "$LOG_FILE"
    state="$new"
  fi
  sleep "$wait"
done
