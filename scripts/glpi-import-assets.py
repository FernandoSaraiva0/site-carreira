#!/usr/bin/env python3
"""Importa ativos de um CSV para o GLPI pela API REST, com simulação por padrão.

Colunas do CSV (separador ';'): name;type;manufacturer;model;location;serial;inventory;site;comment

    # 1) simulação (padrão): valida o CSV e gera previa_importacao.csv, sem tocar no GLPI
    python3 glpi-import-assets.py ativos.csv --entity "Minha Organização"

    # 2) gravar de verdade
    export GLPI_URL=https://glpi.exemplo.local GLPI_USER_TOKEN=... GLPI_APP_TOKEN=...
    python3 glpi-import-assets.py ativos.csv --entity "Minha Organização" --apply

    # cada ativo na entidade filha com o nome do seu "site"
    python3 glpi-import-assets.py ativos.csv --entity "Minha Organização" --entity-per-site --apply

- Itens com o mesmo nome já existentes na entidade são pulados: pode rodar mais de uma vez.
- Tipo, fabricante, modelo e localização são criados nos dropdowns do GLPI se não existirem.
- Avisa nomes e seriais duplicados no CSV antes de gravar. Tokens só por variável de ambiente.
"""
import argparse
import csv
import os
import re
import sys
from collections import Counter

import requests


def clean(v):
    s = re.sub(r"\s+", " ", str(v or "")).strip()
    return s or None


def read_csv(path):
    with open(path, newline="", encoding="utf-8-sig") as f:
        for r in csv.DictReader(f, delimiter=";"):
            r = {k.strip(): clean(v) for k, v in r.items() if k}
            if r.get("name"):
                yield r


class Glpi:
    def __init__(self, url, user_token, app_token=None):
        self.base = url.rstrip("/") + "/apirest.php"
        self.s = requests.Session()
        h = {"Authorization": f"user_token {user_token}"}
        if app_token:
            h["App-Token"] = app_token
        r = self.s.get(f"{self.base}/initSession", headers=h, timeout=30)
        r.raise_for_status()
        self.s.headers.update({"Session-Token": r.json()["session_token"],
                               **({"App-Token": app_token} if app_token else {})})
        self.cache = {}

    def _list(self, itemtype, params=None):
        r = self.s.get(f"{self.base}/{itemtype}", params=params or {}, timeout=60)
        try:
            data = r.json()
        except ValueError:
            sys.exit(f"Resposta inválida do GLPI em {itemtype} (HTTP {r.status_code})")
        if isinstance(data, list) and data and not isinstance(data[0], dict):
            sys.exit(f"GLPI recusou GET /{itemtype} (HTTP {r.status_code}): {data}")
        return data if isinstance(data, list) else []

    def entity(self, name):
        for e in self._list("Entity", {"range": "0-2000"}):
            if e["name"].strip().upper() == name.upper() or e["completename"].strip().upper().endswith(name.upper()):
                self.s.post(f"{self.base}/changeActiveEntities",
                            json={"entities_id": e["id"], "is_recursive": True})
                return e["id"]
        sys.exit(f"Entidade '{name}' não encontrada (ou o token não tem acesso a ela).")

    def children(self, root_id):
        """Entidades filhas (qualquer nível): {NOME_EM_MAIUSCULO: id}."""
        ents = self._list("Entity", {"range": "0-2000"})
        root = next((e for e in ents if e["id"] == root_id), None)
        prefix = (root["completename"] + " > ") if root else ""
        return {e["name"].strip().upper(): e["id"] for e in ents if e["completename"].startswith(prefix)}

    def find(self, itemtype, name, entity_id=None):
        hits = self._list(itemtype, {"searchText[name]": name, "range": "0-50"})
        return next((x for x in hits if x["name"].strip().upper() == name.upper()
                     and (entity_id is None or x.get("entities_id") == entity_id)), None)

    def dropdown(self, itemtype, name, entity_id=None):
        """Devolve o id do item de dropdown, criando-o se não existir (com cache)."""
        if not name:
            return 0
        scope = entity_id if itemtype == "Location" else None
        key = (itemtype, name.upper(), scope)
        if key not in self.cache:
            hit = self.find(itemtype, name, scope)
            if hit:
                self.cache[key] = hit["id"]
            else:
                body = {"name": name}
                if scope is not None:
                    body.update(entities_id=scope, is_recursive=1)
                self.cache[key] = self.s.post(f"{self.base}/{itemtype}", json={"input": body}).json()["id"]
        return self.cache[key]

    def create_asset(self, itemtype, a, entity_id):
        if self.find(itemtype, a["name"], entity_id):
            return "existe"
        low = itemtype.lower()
        body = {
            "name": a["name"], "serial": a.get("serial") or "", "otherserial": a.get("inventory") or "",
            "comment": a.get("comment") or "", "entities_id": entity_id,
            "manufacturers_id": self.dropdown("Manufacturer", a.get("manufacturer")),
            "locations_id": self.dropdown("Location", a.get("location"), entity_id),
            f"{low}types_id": self.dropdown(f"{itemtype}Type", a.get("type")),
        }
        if a.get("model"):
            body[f"{low}models_id"] = self.dropdown(f"{itemtype}Model", a["model"])
        r = self.s.post(f"{self.base}/{itemtype}", json={"input": body})
        return "criado" if r.status_code in (200, 201) else f"ERRO {r.status_code}: {r.text[:120]}"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("csv")
    ap.add_argument("--entity", required=True, help="entidade raiz de destino")
    ap.add_argument("--entity-per-site", action="store_true",
                    help="cada ativo vai para a entidade filha com o nome do seu 'site'")
    ap.add_argument("--itemtype", default="Peripheral",
                    help="Peripheral, PDU, NetworkEquipment, PassiveDCEquipment (nome na API)")
    ap.add_argument("--only-type", help='importa só este tipo, ex.: "Nobreak"')
    ap.add_argument("--apply", action="store_true", help="grava no GLPI (sem isto é só simulação)")
    ap.add_argument("--out", default="previa_importacao.csv")
    a = ap.parse_args()

    assets = list(read_csv(a.csv))
    if a.only_type:
        assets = [x for x in assets if (x.get("type") or "").upper() == a.only_type.upper()]

    names = Counter(x["name"] for x in assets)
    serials = Counter(x["serial"] for x in assets if x.get("serial"))
    for x in assets:
        x["warning"] = "; ".join(filter(None, [
            "NOME DUPLICADO" if names[x["name"]] > 1 else "",
            "SERIAL DUPLICADO" if x.get("serial") and serials[x["serial"]] > 1 else "",
            "sem serial" if not x.get("serial") else ""]))

    if a.apply:
        g = Glpi(os.environ["GLPI_URL"], os.environ["GLPI_USER_TOKEN"], os.environ.get("GLPI_APP_TOKEN"))
        root = g.entity(a.entity)
        kids = g.children(root) if a.entity_per_site else {}
        if a.entity_per_site:
            missing = sorted({x.get("site") or "" for x in assets if (x.get("site") or "").upper() not in kids})
            if missing:
                sys.exit(f"Entidades filhas não encontradas para: {missing}. Nada foi gravado.")
        for x in assets:
            dest = kids[x["site"].upper()] if a.entity_per_site else root
            x["result"] = g.create_asset(a.itemtype, x, dest)
            print(x["name"], x["result"])
    else:
        for x in assets:
            x["result"] = "simulação"

    cols = ["result", "site", "name", "type", "manufacturer", "model", "location", "serial", "inventory", "warning", "comment"]
    with open(a.out, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.DictWriter(f, fieldnames=cols, extrasaction="ignore", delimiter=";")
        w.writeheader()
        w.writerows(assets)
    print(f"\n{len(assets)} ativos -> {a.out}")
    print(Counter(x.get("type") for x in assets))
    print("Com aviso:", sum(1 for x in assets if x["warning"]))


if __name__ == "__main__":
    main()
