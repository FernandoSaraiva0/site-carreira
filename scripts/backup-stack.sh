#!/usr/bin/env bash
# Backup antes de qualquer migração/upgrade.
#   - Zabbix: pg_dump (formato custom)
#   - Volumes pequenos: grafana, nagios (etc/var), portainer, gitlab_config
#   - GitLab: gitlab-backup nativo (fica no volume gitlab_data; cópia local aqui)
# Uso: scripts/backup.sh            (BACKUP_DIR e RETENTION_DAYS opcionais)
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT="${COMPOSE_PROJECT_NAME:-monitoring_stack}"
BACKUP_DIR="${BACKUP_DIR:-./backups}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
DEST="${BACKUP_DIR}/$(date +%F_%H%M)"
umask 077
mkdir -p "$DEST"

echo ">> Zabbix (pg_dump)"
docker exec zabbix-postgres-db pg_dump -U zabbix -Fc zabbix > "$DEST/zabbix.pgdump"

echo ">> Volumes"
for v in grafana_data nagios_etc nagios_var portainer_data gitlab_config; do
  if docker volume inspect "${PROJECT}_${v}" >/dev/null 2>&1; then
    docker run --rm -v "${PROJECT}_${v}:/src:ro" -v "$(cd "$DEST" && pwd):/dest" \
      alpine:3.20 tar czf "/dest/${v}.tgz" -C /src .
    echo "   ok ${v}"
  else
    echo "   (volume ${PROJECT}_${v} não existe, pulando)"
  fi
done

echo ">> GitLab (backup nativo)"
if docker inspect gitlab >/dev/null 2>&1; then
  docker exec gitlab gitlab-backup create CRON=1
  LAST=$(docker exec gitlab sh -c 'ls -t /var/opt/gitlab/backups/*_gitlab_backup.tar | head -1')
  docker cp "gitlab:${LAST}" "$DEST/"
fi

echo ">> Retenção: removendo backups com mais de ${RETENTION_DAYS} dias em ${BACKUP_DIR}"
find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -mtime +"$RETENTION_DAYS" -exec rm -rf {} +

echo "Backup concluído em $DEST"
du -sh "$DEST"
