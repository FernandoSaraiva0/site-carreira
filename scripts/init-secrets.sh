#!/usr/bin/env bash
# Cria ./secrets/*. Se já existir um .env antigo com ZABBIX_DB_PASSWORD e
# GRAFANA_ADMIN_PASSWORD, REAPROVEITA esses valores (o banco do Zabbix já foi
# inicializado com a senha antiga, então ela precisa ser a mesma).
# Nunca sobrescreve arquivo existente.
set -euo pipefail
cd "$(dirname "$0")/.."

umask 077
mkdir -p secrets
chmod 700 secrets   # protege no host; os arquivos são 444 para o usuário do container ler

gen() { openssl rand -base64 48 | tr -d '/+=\n' | cut -c1-28; }

old() {  # valor antigo do .env, sem aspas
  [[ -f .env ]] || return 0
  grep -E "^$1=" .env | head -1 | cut -d= -f2- | sed -E "s/^['\"]//; s/['\"]$//" || true
}

put() {  # nome valor
  local f="secrets/$1"
  if [[ -s "$f" ]]; then echo "mantido : $f"; return; fi
  printf '%s' "$2" > "$f"
  chmod 444 "$f"
  echo "criado  : $f"
}

ZDB="$(old ZABBIX_DB_PASSWORD)";      [[ -n "$ZDB" ]] || { ZDB="$(gen)"; echo "AVISO: senha nova do PostgreSQL só serve em instalação nova (volume vazio)."; }
GRF="$(old GRAFANA_ADMIN_PASSWORD)";  [[ -n "$GRF" ]] || GRF="$(gen)"

put zabbix_db_password "$ZDB"
put grafana_admin_password "$GRF"
put zabbix_grafana_password "$(gen)"   # usuário somente leitura do Grafana no Zabbix

# Portainer: o arquivo guarda o HASH bcrypt; a senha em texto aparece só aqui.
if [[ -s secrets/portainer_admin_hash ]]; then
  echo "mantido : secrets/portainer_admin_hash"
else
  PPASS="$(gen)"
  HASH="$(docker run --rm httpd:2.4-alpine htpasswd -nbB admin "$PPASS" | cut -d: -f2)"
  put portainer_admin_hash "$HASH"
  echo
  echo "Senha inicial do Portainer (usuário admin) - anote agora, não será exibida de novo:"
  echo "  $PPASS"
fi
