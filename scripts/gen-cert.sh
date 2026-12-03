#!/usr/bin/env bash
# Gera certificado autoassinado (nginx + Portainer) com SAN para cada endereço.
# Uso: scripts/gen-cert.sh [-d dias] <ip-ou-fqdn> [<ip-ou-fqdn> ...]
# Ex.:  scripts/gen-cert.sh 192.0.2.10 198.51.100.10
# O primeiro endereço vira o CN. Para certificado confiável por toda a rede, use
# uma CA interna e substitua nginx/certs/server.crt e server.key.
set -euo pipefail
cd "$(dirname "$0")/.."

DAYS=825
if [[ "${1:-}" == "-d" ]]; then DAYS="${2:?falta o número de dias}"; shift 2; fi
[[ $# -ge 1 ]] || { echo "uso: $0 [-d dias] <ip-ou-fqdn> [<ip-ou-fqdn> ...]" >&2; exit 2; }

CN="$1"
SAN="DNS:localhost,IP:127.0.0.1"
for h in "$@"; do
  if [[ "$h" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then SAN="IP:${h},${SAN}"; else SAN="DNS:${h},${SAN}"; fi
done

mkdir -p nginx/certs
umask 077
openssl req -x509 -nodes -newkey rsa:4096 -sha256 -days "$DAYS" \
  -keyout nginx/certs/server.key -out nginx/certs/server.crt \
  -subj "/CN=${CN}" \
  -addext "subjectAltName=${SAN}"
chmod 644 nginx/certs/server.crt
chmod 600 nginx/certs/server.key
echo "Certificado gerado em nginx/certs/ (CN=${CN}, ${DAYS} dias)"
openssl x509 -in nginx/certs/server.crt -noout -subject -enddate -ext subjectAltName
