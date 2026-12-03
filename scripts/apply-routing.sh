#!/usr/bin/env bash
# Policy routing para servidor com duas NICs (rede A e rede B).
#
#   network/apply-routing.sh            # DRY-RUN: só mostra o que faria
#   network/apply-routing.sh --apply    # aplica em tempo de execução (reboot desfaz)
#   network/apply-routing.sh --persist  # aplica e instala serviço systemd + sysctl
#   network/apply-routing.sh --status   # mostra o estado atual
#   network/apply-routing.sh --remove   # desfaz tudo (runtime e persistência)
# Opções: -c <arquivo.conf>   --yes (não pergunta)
#
# O que faz:
#  - tabela de rotas própria por NIC (A e B) com rota conectada + gateway;
#  - marca a conexão pela NIC de entrada (CONNMARK) e roteia as respostas pela
#    tabela dessa NIC, inclusive as dos containers (tráfego DNAT/forward);
#  - rotas estáticas para as demais redes na tabela principal (o tráfego dos
#    containers sai por elas, com masquerade do Docker);
#  - rp_filter "loose" e arp_ignore/arp_announce para host multi-homed;
#  - (ISOLATE_NETS=yes) bloqueia encaminhamento A<->B no DOCKER-USER.
set -euo pipefail

SELF="$(readlink -f "$0")"
HERE="$(dirname "$SELF")"
CONF="$HERE/network.conf"
ACTION=plan
YES=no

TBL_A=101; TBL_B=102
PREF_MARK_A=1100; PREF_MARK_B=1101     # fwmark tem prioridade sobre origem
PREF_SRC_A=1200;  PREF_SRC_B=1201
UNIT=/etc/systemd/system/monitoring-routing.service
SYSCTL_FILE=/etc/sysctl.d/90-monitoring-routing.conf

usage() { sed -n '2,19p' "$SELF" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply)   ACTION=apply ;;
    --persist) ACTION=persist ;;
    --remove)  ACTION=remove ;;
    --status)  ACTION=status ;;
    --yes|-y)  YES=yes ;;
    -c|--conf) CONF="${2:?falta o arquivo}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[[ -f "$CONF" ]] || { echo "config não encontrada: $CONF" >&2; exit 2; }
# shellcheck disable=SC1090
source "$CONF"
: "${ISOLATE_NETS:=yes}"
: "${DEFAULT_VIA:=}"
: "${NET_A_GW:=}"; : "${NET_B_GW:=}"

log()  { printf '%s\n' "$*"; }
warn() { printf 'AVISO: %s\n' "$*" >&2; }
run()  { if [[ $ACTION == plan ]]; then printf '  + %s\n' "$*"; else "$@"; fi; }
runq() { if [[ $ACTION == plan ]]; then printf '  + %s\n' "$*"; else "$@" 2>/dev/null || true; fi; }

# side A|B  ->  define IF IP GW TBL PREF_MARK PREF_SRC
side() {
  case "$1" in
    A) IF=$NET_A_IF; IP=$NET_A_IP; GW=$NET_A_GW; TBL=$TBL_A; PM=$PREF_MARK_A; PS=$PREF_SRC_A ;;
    B) IF=$NET_B_IF; IP=$NET_B_IP; GW=$NET_B_GW; TBL=$TBL_B; PM=$PREF_MARK_B; PS=$PREF_SRC_B ;;
  esac
}

# route_gw <A|B> <gw-opcional>  ->  gateway efetivo da rota (override ou o da rede)
route_gw() {
  if [[ -n ${2:-} ]]; then printf '%s' "$2"; else side "$1"; printf '%s' "$GW"; fi
}

conn_net() {  # rede conectada (ex.: 192.0.2.0/24) da interface, pelo IP
  ip -4 route show dev "$1" proto kernel scope link src "$2" 2>/dev/null | awk 'NR==1{print $1}'
}

in_subnet() {  # in_subnet <ip> <cidr>
  python3 - "$1" "$2" <<'PY' 2>/dev/null
import ipaddress, sys
sys.exit(0 if ipaddress.ip_address(sys.argv[1]) in ipaddress.ip_network(sys.argv[2], strict=False) else 1)
PY
}

validate() {
  local err=0 s cn r dest via
  for s in A B; do
    side "$s"
    if ! ip -4 -o addr show dev "$IF" 2>/dev/null | grep -qE "inet ${IP//./\\.}/"; then
      echo "ERRO: a interface $IF não tem o IP $IP (confira com: ip -4 addr show dev $IF)" >&2; err=1
      continue
    fi
    cn="$(conn_net "$IF" "$IP")"
    if [[ -n $GW && -n $cn ]] && command -v python3 >/dev/null && ! in_subnet "$GW" "$cn"; then
      echo "ERRO: gateway $GW não pertence à rede $cn de $IF" >&2; err=1
    fi
  done
  local gwo g
  for r in ${ROUTES[@]+"${ROUTES[@]}"}; do
    read -r dest via gwo _ <<<"$r"
    case "${via:-?}" in
      A|B) ;;
      *) echo "ERRO: rota $dest sem saída definida (use A ou B em network.conf)" >&2; err=1; continue ;;
    esac
    g="$(route_gw "$via" "${gwo:-}")"
    if [[ -z $g ]]; then
      echo "ERRO: rota $dest via $via sem gateway (preencha NET_${via}_GW ou informe o gateway na rota)" >&2; err=1; continue
    fi
    side "$via"; cn="$(conn_net "$IF" "$IP")"
    if [[ -n $cn ]] && command -v python3 >/dev/null && ! in_subnet "$g" "$cn"; then
      echo "ERRO: rota $dest: gateway $g fora da rede $cn de $IF" >&2; err=1
    fi
  done
  case "$DEFAULT_VIA" in
    "") ;;
    A) [[ -n $NET_A_GW ]] || { echo "ERRO: DEFAULT_VIA=A, mas NET_A_GW está vazio" >&2; err=1; } ;;
    B) [[ -n $NET_B_GW ]] || { echo "ERRO: DEFAULT_VIA=B, mas NET_B_GW está vazio" >&2; err=1; } ;;
    *) echo "ERRO: DEFAULT_VIA deve ser vazio, A ou B" >&2; err=1 ;;
  esac
  return $err
}

confirm() {
  [[ $YES == yes ]] && return 0
  echo "Isto altera rotas, regras e iptables deste servidor."
  echo "Se estiver conectado por SSH numa dessas NICs, mantenha uma segunda sessão aberta."
  echo "Sem --persist, um reboot desfaz tudo."
  read -r -p "Continuar? [s/N] " a
  [[ $a =~ ^[sSyY]$ ]] || { echo "cancelado"; exit 1; }
}

rule_reset() {  # remove TODAS as regras com essa prioridade
  if [[ $ACTION == plan ]]; then printf '  + ip rule del pref %s (se existir)\n' "$1"
  else while ip rule del pref "$1" 2>/dev/null; do :; done; fi
}

hook() {  # hook <tabela> <chain-pai> <chain-nossa>  (idempotente)
  if [[ $ACTION == plan ]]; then printf '  + garantir salto %s -> %s (tabela %s)\n' "$2" "$3" "$1"
  else iptables -t "$1" -C "$2" -j "$3" 2>/dev/null || iptables -t "$1" -I "$2" 1 -j "$3"; fi
}

chain_new() {  # chain_new <tabela> <chain>  (cria se não existir e esvazia)
  runq iptables -t "$1" -N "$2"
  run  iptables -t "$1" -F "$2"
}

do_sysctl() {
  local k
  log "== sysctl (rp_filter loose; arp_ignore/announce nas NICs)"
  for k in \
    net.ipv4.conf.all.rp_filter=2 net.ipv4.conf.default.rp_filter=2 \
    "net.ipv4.conf.$NET_A_IF.rp_filter=2" "net.ipv4.conf.$NET_B_IF.rp_filter=2" \
    "net.ipv4.conf.$NET_A_IF.arp_ignore=1" "net.ipv4.conf.$NET_B_IF.arp_ignore=1" \
    "net.ipv4.conf.$NET_A_IF.arp_announce=2" "net.ipv4.conf.$NET_B_IF.arp_announce=2"; do
    run sysctl -qw "$k"
  done
}

do_tables() {
  local s cn r dest via
  for s in A B; do
    side "$s"
    log "== NIC $IF ($IP): tabela $TBL"
    cn="$(conn_net "$IF" "$IP" || true)"; [[ -n $cn ]] || cn="<rede conectada de $IF>"
    run ip route replace "$cn" dev "$IF" src "$IP" table "$TBL"
    [[ -z $GW ]] || run ip route replace default via "$GW" dev "$IF" table "$TBL"
    rule_reset "$PM"; run ip rule add fwmark "$TBL" lookup "$TBL" pref "$PM"
    rule_reset "$PS"; run ip rule add from "$IP/32" lookup "$TBL" pref "$PS"
  done

  log "== Rotas para as demais redes (tabela principal + tabela da NIC)"
  local gwo g
  for r in ${ROUTES[@]+"${ROUTES[@]}"}; do
    read -r dest via gwo _ <<<"$r"
    g="$(route_gw "${via:-A}" "${gwo:-}")"
    side "${via:-A}"
    [[ -n $g ]] || { warn "pulando $dest (sem gateway)"; continue; }
    run ip route replace "$dest" via "$g" dev "$IF"
    run ip route replace "$dest" via "$g" dev "$IF" table "$TBL"
  done

  if [[ -n $DEFAULT_VIA ]]; then
    side "$DEFAULT_VIA"
    log "== Rota padrão via $IF ($GW)"
    run ip route replace default via "$GW" dev "$IF"
  fi
}

do_marks() {
  log "== Marca de conexão pela NIC de entrada (respostas simétricas)"
  chain_new mangle MON_MARK
  run iptables -t mangle -A MON_MARK -i "$NET_A_IF" -m conntrack --ctstate NEW -j CONNMARK --set-mark "$TBL_A"
  run iptables -t mangle -A MON_MARK -i "$NET_B_IF" -m conntrack --ctstate NEW -j CONNMARK --set-mark "$TBL_B"
  run iptables -t mangle -A MON_MARK -j CONNMARK --restore-mark
  hook mangle PREROUTING MON_MARK
  chain_new mangle MON_MARK_OUT
  run iptables -t mangle -A MON_MARK_OUT -j CONNMARK --restore-mark
  hook mangle OUTPUT MON_MARK_OUT
}

do_isolate() {
  [[ $ISOLATE_NETS == yes ]] || { log "== Isolamento A<->B desativado (ISOLATE_NETS=$ISOLATE_NETS)"; return 0; }
  log "== Isolamento: sem encaminhamento entre $NET_A_IF e $NET_B_IF"
  if [[ $ACTION != plan ]] && ! iptables -nL DOCKER-USER >/dev/null 2>&1; then
    warn "chain DOCKER-USER não existe (Docker parado?). Suba o Docker e rode de novo."
    return 0
  fi
  chain_new filter MON_ISOLATE
  run iptables -A MON_ISOLATE -i "$NET_A_IF" -o "$NET_B_IF" -j DROP
  run iptables -A MON_ISOLATE -i "$NET_B_IF" -o "$NET_A_IF" -j DROP
  run iptables -A MON_ISOLATE -j RETURN
  hook filter DOCKER-USER MON_ISOLATE
}

do_apply() { do_sysctl; do_tables; do_marks; do_isolate; }

do_persist_files() {
  log "== Persistência (systemd + sysctl)"
  if [[ $ACTION == plan ]]; then
    printf '  + gravar %s e %s; systemctl enable monitoring-routing.service\n' "$SYSCTL_FILE" "$UNIT"; return 0
  fi
  cat > "$SYSCTL_FILE" <<EOF
# gerado por apply-routing.sh
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
net.ipv4.conf.$NET_A_IF.rp_filter = 2
net.ipv4.conf.$NET_B_IF.rp_filter = 2
net.ipv4.conf.$NET_A_IF.arp_ignore = 1
net.ipv4.conf.$NET_B_IF.arp_ignore = 1
net.ipv4.conf.$NET_A_IF.arp_announce = 2
net.ipv4.conf.$NET_B_IF.arp_announce = 2
EOF
  cat > "$UNIT" <<EOF
[Unit]
Description=Roteamento (policy routing) das duas NICs da stack de monitoramento
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$SELF --apply --yes -c $CONF

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable monitoring-routing.service
  log "Serviço instalado. Se mover este diretório, rode --persist de novo."
}

do_remove() {
  local s r dest via
  log "== Removendo configuração"
  for s in A B; do
    side "$s"
    rule_reset "$PM"; rule_reset "$PS"
    runq ip route flush table "$TBL"
  done
  local gwo g
  for r in ${ROUTES[@]+"${ROUTES[@]}"}; do
    read -r dest via gwo _ <<<"$r"
    case "${via:-}" in
      A|B) g="$(route_gw "$via" "${gwo:-}")"; side "$via"
           [[ -z $g ]] || runq ip route del "$dest" via "$g" dev "$IF" ;;
    esac
  done
  for c in "mangle PREROUTING MON_MARK" "mangle OUTPUT MON_MARK_OUT" "filter DOCKER-USER MON_ISOLATE"; do
    read -r t p ch <<<"$c"
    runq iptables -t "$t" -D "$p" -j "$ch"
    runq iptables -t "$t" -F "$ch"
    runq iptables -t "$t" -X "$ch"
  done
  if [[ $ACTION != plan ]]; then
    systemctl disable monitoring-routing.service 2>/dev/null || true
    rm -f "$UNIT" "$SYSCTL_FILE"
    systemctl daemon-reload 2>/dev/null || true
  fi
  log "Removido. As rotas estáticas do sistema (netplan/interfaces) não foram tocadas."
}

do_status() {
  log "== ip rule";                 ip rule
  log "== tabela $TBL_A ($NET_A_IF)"; ip route show table "$TBL_A" || true
  log "== tabela $TBL_B ($NET_B_IF)"; ip route show table "$TBL_B" || true
  log "== rotas (principal)";       ip route
  log "== mangle";                  iptables -t mangle -S MON_MARK 2>/dev/null || true
  log "== isolamento";              iptables -S MON_ISOLATE 2>/dev/null || true
  log "== sysctl";                  sysctl net.ipv4.ip_forward net.ipv4.conf.all.rp_filter
  [[ -f $UNIT ]] && log "== serviço: $(systemctl is-enabled monitoring-routing.service 2>/dev/null)"
  log
  log "Testes: de um host em cada rede, acesse https://<IP-da-NIC>/ ; no servidor:"
  log "  ip route get <ip-de-uma-rede-remota>      # deve sair pela NIC/gateway configurados"
  log "  ip route get <ip-cliente> mark $TBL_A     # resposta pela NIC A"
}

case "$ACTION" in
  status) do_status ;;
  remove) confirm; do_remove ;;
  plan)
    log "# DRY-RUN: nada será alterado. Use --apply para aplicar."
    if validate; then log "# validação: OK"; else warn "há pendências acima; --apply será recusado."; fi
    do_apply ;;
  apply|persist)
    validate || { echo "Corrija o network.conf e rode de novo." >&2; exit 1; }
    confirm
    do_apply
    [[ $ACTION == persist ]] && do_persist_files
    log "Concluído. Verifique com: $0 --status" ;;
esac
