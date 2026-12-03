#!/usr/bin/env python3
"""Cria (ou atualiza) no Zabbix o usuário somente leitura usado pelo Grafana.

- Cria o grupo de usuários "Grafana-ReadOnly" com permissão de LEITURA em todos
  os grupos de hosts existentes.
- Cria o usuário "grafana" (papel User) nesse grupo, com a senha de
  secrets/zabbix_grafana_password (gerada por scripts/init-secrets.sh).
- Pode ser executado de novo: sincroniza as permissões com os grupos de hosts
  atuais (rode sempre que criar um grupo de hosts novo) e reaplica a senha.

Uso (no servidor da stack, a porta 8082 só escuta em 127.0.0.1):
    python3 scripts/zabbix-grafana-user.py
A senha do Admin do Zabbix é pedida no terminal (ou use ZBX_ADMIN_PASSWORD).
Requer Zabbix 6.0 ou superior.
"""
import argparse
import getpass
import json
import os
import sys
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SECRET = os.path.join(HERE, "..", "secrets", "zabbix_grafana_password")


class Zabbix:
    def __init__(self, url):
        self.url = url
        self.token = None
        self.n = 0

    def call(self, method, params=None, auth=True):
        self.n += 1
        body = json.dumps({
            "jsonrpc": "2.0",
            "method": method,
            "params": [] if params is None else params,
            "id": self.n,
        }).encode()
        headers = {"Content-Type": "application/json-rpc"}
        if auth and self.token:
            headers["Authorization"] = "Bearer " + self.token
        req = urllib.request.Request(self.url, body, headers)
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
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
    ap.add_argument("--secret-file", default=DEFAULT_SECRET)
    ap.add_argument("--username", default="grafana")
    ap.add_argument("--group", default="Grafana-ReadOnly")
    a = ap.parse_args()

    try:
        with open(a.secret_file) as f:
            password = f.read().strip()
    except OSError as e:
        sys.exit(f"Não consegui ler {a.secret_file} (rode scripts/init-secrets.sh): {e}")
    if not password:
        sys.exit(f"{a.secret_file} está vazio")

    admin_pass = os.environ.get("ZBX_ADMIN_PASSWORD") or getpass.getpass(f"Senha do usuário {a.admin_user} no Zabbix: ")

    z = Zabbix(a.url)
    ver = z.call("apiinfo.version", auth=False)
    major, minor = (int(x) for x in ver.split(".")[:2])
    print(f"Zabbix API {ver}")
    if (major, minor) < (6, 0):
        sys.exit("Este script requer Zabbix 6.0 ou superior.")

    z.token = z.call("user.login", {"username": a.admin_user, "password": admin_pass}, auth=False)

    # --- grupo de usuários com leitura em todos os grupos de hosts -------------
    groups = z.call("hostgroup.get", {"output": ["groupid"]})
    rights = [{"id": g["groupid"], "permission": 2} for g in groups]
    rights_key = "hostgroup_rights" if (major, minor) >= (6, 2) else "rights"

    found = z.call("usergroup.get", {"output": ["usrgrpid"], "filter": {"name": a.group}})
    if found:
        usrgrpid = found[0]["usrgrpid"]
        z.call("usergroup.update", {"usrgrpid": usrgrpid, rights_key: rights})
        print(f"Grupo '{a.group}' atualizado ({len(rights)} grupos de hosts, leitura)")
    else:
        usrgrpid = z.call("usergroup.create", {"name": a.group, rights_key: rights})["usrgrpids"][0]
        print(f"Grupo '{a.group}' criado ({len(rights)} grupos de hosts, leitura)")

    # --- papel "User" (tipo 1), sem depender do nome (pode estar traduzido) -----
    roles = z.call("role.get", {"output": ["roleid", "name"], "filter": {"type": 1}, "sortfield": "roleid"})
    if not roles:
        sys.exit("Nenhum papel do tipo 'User' encontrado no Zabbix.")
    roleid = roles[0]["roleid"]

    # --- usuário ---------------------------------------------------------------
    found = z.call("user.get", {"output": ["userid"], "filter": {"username": a.username}})
    usrgrps = [{"usrgrpid": usrgrpid}]
    if found:
        z.call("user.update", {"userid": found[0]["userid"], "passwd": password, "roleid": roleid, "usrgrps": usrgrps})
        print(f"Usuário '{a.username}' atualizado (senha reaplicada)")
    else:
        z.call("user.create", {"username": a.username, "passwd": password, "roleid": roleid, "usrgrps": usrgrps})
        print(f"Usuário '{a.username}' criado")

    print("Pronto. No Grafana: Connections > Data sources > Zabbix > 'Save & test'.")


if __name__ == "__main__":
    main()
