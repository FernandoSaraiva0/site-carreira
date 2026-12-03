#!/usr/bin/env bash
# Consulta o estado de várias unidades remotas por SSH (autenticação por chave) e
# mostra um resumo colorido. O script remoto devolve 0 (operando) ou outro código.
# Inventário: um "nome;host" por linha em units.txt
# Uso: ./check-units-ssh.sh [units.txt]
set -uo pipefail

UNITS_FILE="${1:-units.txt}"
SSH_USER="${SSH_USER:-suporte}"
REMOTE_CMD="${REMOTE_CMD:-/opt/scripts/unit-status.sh}"

RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; NC=$'\033[0m'

[[ -r "$UNITS_FILE" ]] || { echo "Inventário $UNITS_FILE não encontrado" >&2; exit 1; }

check_unit() {
  local name="$1" host="$2" out rc
  out=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$SSH_USER@$host" "$REMOTE_CMD" 2>&1); rc=$?
  if   [[ $rc -eq 0 && "$out" == "0" ]]; then echo "${GREEN}✔ $name: operando${NC}"
  elif [[ $rc -eq 0 ]];                  then echo "${RED}✘ $name: parada (código $out)${NC}"
  elif [[ $rc -eq 1 ]];                  then echo "${YELLOW}⚠ $name: retorno inválido${NC}"
  else                                        echo "${RED}✘ $name: sem acesso (${out:0:60})${NC}"
  fi
}

echo -e "\n${YELLOW}=== Verificando unidades ===${NC}\n"
while IFS=';' read -r name host; do
  [[ -z "${name:-}" || "$name" == \#* ]] && continue
  check_unit "$name" "$host"
done < "$UNITS_FILE"
echo -e "\n${YELLOW}=== Verificação concluída ===${NC}\n"
