#!/usr/bin/env python3
"""Importa inventario/equipamentos.csv no Zabbix (API JSON-RPC).

    python3 scripts/zabbix-import-hosts.py --dry-run     # só mostra o que faria
    python3 scripts/zabbix-import-hosts.py               # cria/atualiza

Para cada linha com monitorar=sim:
  - grupos de hosts  "Site/<site>"  e  "Tipo/<tipo>"  (criados se faltarem)
  - template "ICMP Ping" (ping/perda/latência; sem agente nem SNMP)
  - tags  site=<P>  tipo=<t>
Pode rodar de novo: hosts existentes (mesmo nome técnico) têm grupos, template,
tags e IP sincronizados; nada é removido. Senha do Admin: pedida ou ZBX_ADMIN_PASSWORD.
A porta 8082 do servidor escuta só em 127.0.0.1 (rode no próprio servidor).
"""
import argparse, csv, getpass, json, os, sys, urllib.error, urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CSV_IN = os.path.join(ROOT, "inventario", "equipamentos.csv")


class Zabbix:
    def __init__(self, url):
        self.url, self.token, self.n = url, None, 0

    def call(self, method, params=None, auth=True):
        self.n += 1
        body = json.dumps({"jsonrpc": "2.0", "method": method,
                           "params": [] if params is None else params, "id": self.n}).encode()
        h = {"Content-Type": "application/json-rpc"}
        if auth and self.token:
            h["Authorization"] = "Bearer " + self.token
        try:
            with urllib.request.urlopen(urllib.request.Request(self.url, body, h), timeout=60) as r:
                resp = json.load(r)
        except (urllib.error.URLError, OSError) as e:
            sys.exit(f"Não consegui falar com {self.url}: {e}")
        if "error" in resp:
            e = resp["error"]
            sys.exit(f"Zabbix API ({method}): {e.get('message')} - {e.get('data')}")
        return resp["result"]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--url", default=os.environ.get("ZBX_URL", "http://127.0.0.1:8082/api_jsonrpc.php"))
    ap.add_argument("--admin-user", default=os.environ.get("ZBX_ADMIN_USER", "Admin"))
    ap.add_argument("--csv", default=CSV_IN)
    ap.add_argument("--template", default="ICMP Ping")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()

    with open(a.csv, encoding="utf-8") as f:
        rows = [r for r in csv.DictReader(f) if r["monitorar"].strip().lower() == "sim"]
    print(f"{len(rows)} equipamentos com monitorar=sim")

    z = Zabbix(a.url)
    ver = z.call("apiinfo.version", auth=False)
    major = int(ver.split(".")[0])
    print("Zabbix API", ver)
    if major < 6:
        sys.exit("Requer Zabbix 6.0 ou superior.")
    pw = os.environ.get("ZBX_ADMIN_PASSWORD") or getpass.getpass(f"Senha de {a.admin_user}: ")
    z.token = z.call("user.login", {"username": a.admin_user, "password": pw}, auth=False)

    tpl = z.call("template.get", {"output": ["templateid"], "filter": {"host": [a.template]}}) or \
        z.call("template.get", {"output": ["templateid"], "filter": {"name": [a.template]}})
    if not tpl:
        sys.exit(f'Template "{a.template}" não encontrado (use --template com o nome exato).')
    tid = tpl[0]["templateid"]

    want = {f"Site/{r['site']}" for r in rows} | {f"Tipo/{r['tipo']}" for r in rows}
    have = {g["name"]: g["groupid"] for g in z.call("hostgroup.get", {"output": ["groupid", "name"]})}
    for g in sorted(want - set(have)):
        print("grupo novo:", g)
        if not a.dry_run:
            have[g] = z.call("hostgroup.create", {"name": g})["groupids"][0]

    existing = {h["host"]: h for h in z.call("host.get", {
        "output": ["hostid", "host"], "selectInterfaces": ["interfaceid", "ip"],
        "filter": {"host": [r["hostname"] for r in rows]}})}

    new = upd = 0
    for r in rows:
        groups = [{"groupid": have.get(f"Site/{r['site']}", "0")},
                  {"groupid": have.get(f"Tipo/{r['tipo']}", "0")}]
        tags = [{"tag": "site", "value": r["site"]}, {"tag": "tipo", "value": r["tipo"]}]
        name = f"{r['descricao']} ({r['ip']})"
        h = existing.get(r["hostname"])
        if h is None:
            new += 1
            if not a.dry_run:
                z.call("host.create", {
                    "host": r["hostname"], "name": name, "groups": groups, "tags": tags,
                    "templates": [{"templateid": tid}],
                    "interfaces": [{"type": 1, "main": 1, "useip": 1, "ip": r["ip"],
                                    "dns": "", "port": "10050"}]})
        else:
            upd += 1
            if not a.dry_run:
                z.call("host.update", {"hostid": h["hostid"], "name": name, "groups": groups,
                                       "tags": tags, "templates": [{"templateid": tid}]})
                for itf in h.get("interfaces", [])[:1]:
                    if itf["ip"] != r["ip"]:
                        z.call("hostinterface.update", {"interfaceid": itf["interfaceid"], "ip": r["ip"]})
    print(f"{'(simulação) ' if a.dry_run else ''}novos: {new}  atualizados: {upd}")


main()
