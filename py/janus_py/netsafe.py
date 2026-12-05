"""Comprueba que una URL es pública antes de pedirla (evita que datos externos, como la base de
WhatsMyName o una web, hagan que Janus pida direcciones de tu red interna o de tu propia máquina).

  python -m janus_py.netsafe URL      -> rc 0 si es segura, 1 si no
"""
from __future__ import annotations

import ipaddress
import re
import sys
from urllib.parse import urlsplit

_BAD_SUFFIX = (".local", ".localhost", ".internal", ".lan", ".home", ".intranet", ".corp", ".arpa")


def is_public_url(url: str) -> bool:
    try:
        p = urlsplit(url.strip())
    except ValueError:
        return False
    if p.scheme not in ("http", "https") or not p.hostname or p.username or p.password:
        return False
    host = p.hostname.rstrip(".").lower()
    if host == "localhost" or host.endswith(_BAD_SUFFIX) or "." not in host and not host.startswith("["):
        return False
    try:
        ip = ipaddress.ip_address(host.strip("[]"))
    except ValueError:
        # Nombres: solo letras, dígitos, guiones y puntos (nada de trucos con caracteres raros)
        return bool(re.fullmatch(r"[a-z0-9.-]+", host)) and not re.fullmatch(r"[0-9.]+", host)
    return ip.is_global


def main(argv: list[str]) -> int:
    return 0 if argv and is_public_url(argv[0]) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
