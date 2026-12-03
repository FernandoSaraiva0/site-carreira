#!/usr/bin/env bash
# Corrige o caso em que uma interface secundária assume a rota padrão e derruba a
# conectividade que a interface principal deveria prover.
# Estratégia: se o ping falha, derruba a secundária, espera a principal restaurar
# a conectividade e só então religa a secundária.
# Uso (cron, a cada 30 min):  */30 * * * * root /opt/scripts/nic-failover-guard.sh
set -euo pipefail

TARGET="${TARGET:?defina TARGET (host usado como teste de conectividade)}"
PROBLEM_IF="${PROBLEM_IF:-enp2s0}"
MAIN_IF="${MAIN_IF:-eno1}"
MAX_ATTEMPTS="${MAX_ATTEMPTS:-50}"
LOG_FILE="${LOG_FILE:-/var/log/nic-failover-guard-$(date +%F).log}"

log() { printf '%s | %s\n' "$(date '+%F %T')" "$*" >> "$LOG_FILE"; }
reachable() { ping -c 3 -W 2 "$TARGET" >/dev/null 2>&1; }

if reachable; then exit 0; fi

log "sem conectividade com $TARGET: derrubando $PROBLEM_IF (principal: $MAIN_IF)"
ip link set "$PROBLEM_IF" down
sleep 15

for ((i = 1; i <= MAX_ATTEMPTS; i++)); do
  if reachable; then
    log "conectividade restaurada via $MAIN_IF na tentativa $i"
    ip link set "$PROBLEM_IF" up
    log "$PROBLEM_IF religada"
    exit 0
  fi
  log "tentativa $i/$MAX_ATTEMPTS sem resposta"
  sleep 15
done

log "ERRO: conectividade não restaurada após $MAX_ATTEMPTS tentativas"
exit 1
