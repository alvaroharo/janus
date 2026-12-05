"""WhatsMyName (https://github.com/WebBreacher/WhatsMyName): la base de comprobaciones de
nombres de usuario más mantenida por la comunidad OSINT (600+ sitios).

  python -m janus_py.wmn plan <wmn-data.json> <usuario>   -> una comprobación por línea (campos en base64 separados por |)
  python -m janus_py.wmn info <wmn-data.json>             -> "N sitios"

Bash hace las peticiones (proxy, Tor, ritmo); aquí solo se prepara el plan.
"""
from __future__ import annotations

import base64
import json
import re
import sys
from urllib.parse import quote

from .netsafe import is_public_url


def b64(s) -> str:
    return base64.b64encode(str(s or "").encode()).decode()


def load(path: str) -> list[dict]:
    data = json.load(open(path, encoding="utf-8"))
    sites = data.get("sites", data if isinstance(data, list) else [])
    return [s for s in sites if isinstance(s, dict) and s.get("uri_check") and s.get("valid", True) is not False]


_HDR_NAME = re.compile(r"^[A-Za-z0-9-]{1,64}$")


def plan(path: str, user: str) -> int:
    acc = quote(user, safe="")
    for s in load(path):
        url = s["uri_check"].replace("{account}", acc)
        # Una base alterada no debe poder hacer que pidas direcciones internas o raras
        if not is_public_url(url):
            continue
        hdrs = s.get("headers") if isinstance(s.get("headers"), dict) else {}
        hdrs = {k: v for k, v in hdrs.items() if isinstance(k, str) and _HDR_NAME.match(k)
                and isinstance(v, str) and "\n" not in v and "\r" not in v and len(v) < 512}
        s["headers"] = hdrs
        body = s.get("post_body") or ""
        body = body.replace("{account}", user) if body else ""
        pretty = (s.get("uri_pretty") or s["uri_check"]).replace("{account}", acc)
        print("|".join([
            b64(s.get("name")), b64(s.get("cat", "")), "POST" if body else "GET", b64(url), b64(body),
            b64(json.dumps(s.get("headers") or {})), str(s.get("e_code", 200)), b64(s.get("e_string", "")),
            str(s.get("m_code", "")), b64(s.get("m_string", "")), b64(pretty),
        ]))
    return 0


def main(argv: list[str]) -> int:
    if len(argv) >= 3 and argv[0] == "plan":
        return plan(argv[1], argv[2])
    if len(argv) >= 2 and argv[0] == "info":
        print(f"{len(load(argv[1]))} sitios")
        return 0
    print(__doc__, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
