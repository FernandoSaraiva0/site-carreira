#!/usr/bin/env bash
# Lê os containers que estão rodando AGORA e imprime as linhas do .env com a
# versão detectada + digest da imagem (pin imutável: <versão>@sha256:...).
# Rode na stack ATUAL, antes de migrar:   scripts/pin-versions.sh >> .env
set -uo pipefail

digest() {   # $1 = container
  local img
  img=$(docker inspect -f '{{.Image}}' "$1" 2>/dev/null) || return 0
  docker image inspect -f '{{if .RepoDigests}}{{index .RepoDigests 0}}{{end}}' "$img" 2>/dev/null | sed 's/.*@//'
}
cfg_tag() {  # tag configurada no container (fallback quando a versão não é detectada)
  docker inspect -f '{{.Config.Image}}' "$1" 2>/dev/null | awk -F: '{print $NF}'
}
emit() {     # $1=VAR $2=container $3=versão-detectada(ou vazio)
  local var="$1" ctn="$2" ver="$3" dg tag
  if ! docker inspect "$ctn" >/dev/null 2>&1; then
    echo "# $var: container '$ctn' não encontrado" >&2; echo "$var="; return
  fi
  dg=$(digest "$ctn")
  tag="${ver:-$(cfg_tag "$ctn")}"
  [[ -z "$ver" ]] && echo "# $var: versão não detectada, usando a tag configurada ($tag) - troque por uma versão explícita" >&2
  if [[ -n "$dg" ]]; then echo "$var=${tag}@${dg}"; else echo "$var=${tag}"; fi
}

PG=$(docker exec zabbix-postgres-db postgres --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -1)
ZS=$(docker exec zabbix-server zabbix_server -V 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
ZW=$(docker exec zabbix-web zabbix_server -V 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
GF=$(docker exec grafana wget -qO- http://127.0.0.1:3000/grafana/api/health 2>/dev/null | grep -oE '"version": *"[^"]+"' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
NG=$(docker exec monitoring-nginx nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
GL=$(docker exec gitlab cat /opt/gitlab/embedded/service/gitlab-rails/VERSION 2>/dev/null | tr -d '[:space:]')
DD=$(docker exec docker-dind docker version --format '{{.Server.Version}}' 2>/dev/null | tr -d '[:space:]')
RN=$(docker exec gitlab-runner gitlab-runner --version 2>/dev/null | grep -i '^Version' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
NA=$(docker exec nagios-core /opt/nagios/bin/nagios --version 2>/dev/null | grep -oE 'Nagios Core [0-9.]+' | grep -oE '[0-9.]+$' | head -1)

echo "# --- gerado por pin-versions.sh em $(date -u +%FT%TZ) ---"
emit NGINX_TAG        monitoring-nginx     "${NG:+${NG}-alpine}"
emit POSTGRES_TAG     zabbix-postgres-db   "${PG:+${PG}-alpine}"
emit ZABBIX_SERVER_TAG zabbix-server       "${ZS:+alpine-${ZS}}"
emit ZABBIX_WEB_TAG   zabbix-web           "${ZW:+alpine-${ZW}}"
emit GRAFANA_TAG      grafana              "${GF}"
emit NAGIOS_TAG       nagios-core          "${NA}"
emit GITLAB_TAG       gitlab               "${GL:+${GL}-ce.0}"
emit DIND_TAG         docker-dind          "${DD:+${DD}-dind}"
emit RUNNER_TAG       gitlab-runner        "${RN:+v${RN}}"
echo "PORTAINER_TAG=lts"

# Aviso útil: server e web do Zabbix precisam estar na MESMA versão
if [[ -n "$ZS" && -n "$ZW" && "$ZS" != "$ZW" ]]; then
  echo "# ATENCAO: zabbix-server ($ZS) e zabbix-web ($ZW) estão em versões diferentes" >&2
fi
