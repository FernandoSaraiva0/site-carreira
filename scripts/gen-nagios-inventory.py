#!/usr/bin/env python3
"""Gera nagios_conf/inventario.cfg a partir de inventario/equipamentos.csv.

    python3 scripts/gen-nagios-inventory.py            # grava nagios_conf/inventario.cfg
    python3 scripts/gen-nagios-inventory.py --check    # só valida e mostra o resumo

- Entram só as linhas com monitorar=sim. Para incluir/excluir um equipamento,
  edite a coluna "monitorar" do CSV e gere de novo (não edite o .cfg à mão).
- Hostgroups: site-<site> e tipo-<tipo>.
- Cada host tem como "parent" o gateway da sua rede /24 (quando existe no CSV):
  se o gateway cair, os demais aparecem como UNREACHABLE em vez de DOWN e não
  geram uma enxurrada de alertas.
- IPs que já existem em nagios_conf/hosts.cfg (escrito à mão) são ignorados.
"""
import argparse, csv, os, re, sys
from collections import defaultdict

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CSV_IN = os.path.join(ROOT, "inventario", "equipamentos.csv")
HAND = os.path.join(ROOT, "nagios_conf", "hosts.cfg")
OUT = os.path.join(ROOT, "nagios_conf", "inventario.cfg")
# tipos que ganham serviço PING (RTT/perda) além do check de host
PING_TIPOS = ["gateway", "firewall", "switch", "servidor", "radio", "ups", "plc"]


def clean(s):
    return re.sub(r"[;#\\\n\r]", " ", s).strip()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--csv", default=CSV_IN)
    ap.add_argument("--out", default=OUT)
    a = ap.parse_args()

    with open(a.csv, encoding="utf-8") as f:
        rows = list(csv.DictReader(f))

    hand_ips = set()
    if os.path.exists(HAND):
        for m in re.finditer(r"^\s*address\s+(\S+)", open(HAND, encoding="utf-8").read(), re.M):
            hand_ips.add(m.group(1))

    sel, skipped = [], defaultdict(int)
    for r in rows:
        if r["monitorar"].strip().lower() != "sim":
            skipped["monitorar=nao"] += 1
        elif r["ip"] in hand_ips:
            skipped["já em hosts.cfg"] += 1
        else:
            sel.append(r)

    names = [r["hostname"] for r in sel]
    if len(set(names)) != len(names):
        sys.exit("hostname repetido no CSV")
    if len({r["ip"] for r in sel}) != len(sel):
        sys.exit("IP repetido entre linhas monitoradas")
    for n in names:
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", n):
            sys.exit(f"hostname inválido: {n}")

    gw_by_net = {}
    for r in sel:
        if r["tipo"] in ("gateway", "firewall") and r["ip"].endswith(".9"):
            gw_by_net[r["ip"].rsplit(".", 1)[0]] = r["hostname"]

    sites = sorted({r["site"] for r in sel})
    tipos = sorted({r["tipo"] for r in sel})

    o = ["; GERADO por scripts/gen-nagios-inventory.py a partir de inventario/equipamentos.csv",
         "; NÃO edite este arquivo: altere o CSV e gere de novo.",
         f"; {len(sel)} equipamentos", ""]
    o.append("""define host {
    name                    field-host
    use                     stack-host
    check_command           check-host-alive
    check_interval          5
    retry_interval          1
    max_check_attempts      3
    register                0
}
""")
    for p in sites:
        o.append(f"define hostgroup {{\n    hostgroup_name  site-{p.lower()}\n    alias           Site {p}\n}}\n")
    for t in tipos:
        o.append(f"define hostgroup {{\n    hostgroup_name  tipo-{t}\n    alias           Tipo: {t}\n}}\n")

    for r in sel:
        net = r["ip"].rsplit(".", 1)[0]
        parent = gw_by_net.get(net)
        o.append("define host {\n"
                 f"    use         field-host\n"
                 f"    host_name   {r['hostname']}\n"
                 f"    alias       {clean(r['descricao'])}\n"
                 f"    address     {r['ip']}\n"
                 f"    hostgroups  site-{r['site'].lower()},tipo-{r['tipo']}\n"
                 + (f"    parents     {parent}\n" if parent and parent != r["hostname"] else "")
                 + "}\n")

    used = [t for t in PING_TIPOS if t in tipos]
    if used:
        o.append("define service {\n    use                  generic-service\n"
                 f"    hostgroup_name       {','.join('tipo-' + t for t in used)}\n"
                 "    service_description  PING\n"
                 "    check_command        check_ping!100.0,20%!500.0,60%\n}\n")

    text = "\n".join(o)
    print(f"{len(sel)} hosts, {len(sites)} sites, {len(tipos)} tipos, "
          f"{sum(1 for r in sel if gw_by_net.get(r['ip'].rsplit('.',1)[0]))} com parent; "
          f"ignorados: {dict(skipped)}")
    if a.check:
        return
    with open(a.out, "w", encoding="utf-8") as f:
        f.write(text)
    print("gravado:", os.path.relpath(a.out, ROOT))


main()
