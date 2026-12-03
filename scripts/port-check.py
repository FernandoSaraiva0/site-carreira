#!/usr/bin/env python3
"""Testa se portas TCP de um host respondem (diagnóstico de firewall/serviços).

    python3 port-check.py <host> 22 80 443
    python3 port-check.py <host> --ports-file portas.txt --timeout 3
"""
import argparse
import socket
import sys


def check_ports(host: str, ports: list[int], timeout: float = 2.0) -> dict[int, str]:
    try:
        ip = socket.gethostbyname(host)
    except socket.gaierror:
        sys.exit(f"[ERRO] Não foi possível resolver {host}")
    print(f"[INFO] {host} -> {ip}\n")

    results: dict[int, str] = {}
    for port in ports:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.settimeout(timeout)
            try:
                rc = s.connect_ex((ip, port))
                results[port] = "aberta" if rc == 0 else "fechada/filtrada"
            except socket.timeout:
                results[port] = "timeout"
            except OSError as e:
                results[port] = f"erro: {e}"
        print(f"  {port:>5}  {results[port]}")
    return results


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("host")
    ap.add_argument("ports", nargs="*", type=int)
    ap.add_argument("--ports-file", help="arquivo com uma porta por linha")
    ap.add_argument("--timeout", type=float, default=2.0)
    a = ap.parse_args()

    ports = list(a.ports)
    if a.ports_file:
        with open(a.ports_file) as f:
            ports += [int(x) for x in f.read().split() if x.isdigit()]
    if not ports:
        ap.error("informe ao menos uma porta")

    res = check_ports(a.host, ports, a.timeout)
    closed = [p for p, r in res.items() if r != "aberta"]
    print(f"\n{len(res) - len(closed)}/{len(res)} portas abertas")
    sys.exit(1 if closed else 0)


if __name__ == "__main__":
    main()
