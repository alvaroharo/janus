"""Segundo intento con curl_cffi en lo que bloquearon los antibots (Cloudflare y similares).

curl_cffi hace las peticiones con la huella TLS/HTTP2 de Chrome; muchas webs que cortan a curl o a
requests por su huella responden con normalidad. No resuelve los retos de JavaScript ni los
CAPTCHA "de verdad": solo los bloqueos por huella.

  python -m janus_py.antibot status                      -> "ok <versión>" (rc 0) o "missing" (rc 1)
  python -m janus_py.antibot check   CARPETA_HITS        -> repite las comprobaciones bloqueadas
  python -m janus_py.antibot repage  PERFILES USUARIO DIR -> reabre páginas de perfil bloqueadas

Reglas:
  - Respeta Tor y el proxy de Janus (JANUS_USE_TOR / JANUS_TOR_PROXY / JANUS_PROXY).
  - Solo pide URLs públicas (nunca la red interna ni la propia máquina) y sigue las
    redirecciones a mano comprobando cada salto.
  - Pruebas: con JANUS_CFFI_MOCK=fichero (regex<TAB>fichero<TAB>código) no hay red.
"""
from __future__ import annotations

import concurrent.futures as cf
import ipaddress
import json
import os
import re
import socket
import subprocess
import sys
import threading
from pathlib import Path
from urllib.parse import urljoin, urlsplit

from .netsafe import is_public_url

MAX_BODY = 1_000_000
TIMEOUT = int(os.environ.get("JANUS_TIMEOUT", "15") or 15)
WORKERS = 8


# ---------------------------------------------------------------------------
#  Cliente
# ---------------------------------------------------------------------------
def _mock_map():
    p = os.environ.get("JANUS_CFFI_MOCK")
    if not p:
        return None
    base = Path(p).parent
    rows = []
    for l in Path(p).read_text().splitlines():
        if not l.strip() or l.startswith("#"):
            continue
        c = l.split("\t")
        rows.append((re.compile(c[0]), base / c[1], int(c[2]) if len(c) > 2 and c[2] else 200))
    return rows


def available() -> str:
    if _mock_map() is not None:
        return "mock"
    try:
        import curl_cffi  # noqa: F401
        return getattr(curl_cffi, "__version__", "?")
    except Exception:
        return ""


def _proxy() -> str:
    if os.environ.get("JANUS_USE_TOR", "0") == "1":
        return os.environ.get("JANUS_TOR_PROXY", "socks5h://127.0.0.1:9050")
    return os.environ.get("JANUS_PROXY", "")


def _resolves_public(host: str) -> bool:
    """Sin proxy, el nombre también debe resolver a IPs públicas (evita que un dominio
    apunte a la red interna). Con proxy/Tor resuelve el proxy: no se comprueba aquí."""
    try:
        infos = socket.getaddrinfo(host, None)
    except OSError:
        return True          # que falle la petición, no la comprobación
    return all(ipaddress.ip_address(i[4][0].split("%")[0]).is_global for i in infos)


_local = threading.local()


def _get_session():
    # Una sesión por hilo: las sesiones de curl_cffi no se comparten entre hilos
    if getattr(_local, "s", None) is None:
        from curl_cffi import requests as creq
        _local.s = creq.Session(impersonate="chrome")
    return _local.s


def fetch(url: str, method: str = "GET", data: str = "", headers: dict | None = None):
    """-> (código, bytes del cuerpo, url final). Código 0 = sin respuesta o URL no permitida."""
    mm = _mock_map()
    if mm is not None:
        for rx, f, code in mm:
            if rx.search(url):
                return code, f.read_bytes()[:MAX_BODY], url
        return 404, b"", url
    proxy = _proxy()
    proxies = {"http": proxy, "https": proxy} if proxy else None
    for _ in range(6):                          # redirecciones a mano: cada salto se revisa
        if not is_public_url(url):
            return 0, b"", url
        if not proxy and not _resolves_public(urlsplit(url).hostname or ""):
            return 0, b"", url
        try:
            r = _get_session().request(method, url, data=data or None, headers=headers or None,
                                       proxies=proxies, timeout=TIMEOUT, allow_redirects=False)
        except Exception:
            return 0, b"", url
        if r.status_code in (301, 302, 303, 307, 308) and r.headers.get("location"):
            url = urljoin(url, r.headers["location"])
            if r.status_code == 303:
                method, data = "GET", ""
            continue
        return r.status_code, (r.content or b"")[:MAX_BODY], url
    return 0, b"", url


# ---------------------------------------------------------------------------
#  check: comprobaciones de sitios que respondieron 403/429/503
#  Especificación (.retry_*.json, la escribe username_check):
#   {kind: wmn|status|json|absent|present, name, method, url, ctl_url, body, ctl_body,
#    headers, e_code, e_string, m_string, sig, ctl_sig, profile, source, code_file, slug}
# ---------------------------------------------------------------------------
def _exists(spec: dict, code: int, body: bytes, sig: str) -> bool:
    k = spec.get("kind")
    text = body.decode("utf-8", "replace")
    if k == "wmn":
        if code != int(spec.get("e_code") or 200):
            return False
        if spec.get("e_string") and spec["e_string"] not in text:
            return False
        if spec.get("m_string") and spec["m_string"] in text:
            return False
        return True
    if code != 200:
        return False
    if k == "status":
        return True
    if k in ("absent", "present"):
        try:
            hit = re.search(sig, text, re.I) is not None
        except re.error:
            return False
        return hit if k == "present" else not hit
    if k == "json":
        try:
            out = subprocess.run(["jq", "-r", f"{sig} // empty"], input=body, capture_output=True, timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            return False
        return out.returncode == 0 and bool(out.stdout.strip())
    return False


def _check_one(spec: dict, hit_dir: Path):
    code, body, _ = fetch(spec["url"], spec.get("method") or "GET", spec.get("body") or "", spec.get("headers"))
    if code == 0:
        return None
    Path(spec["code_file"]).write_text(f"{code}\n")       # ya no cuenta como "bloqueado" si respondió
    if not _exists(spec, code, body, spec.get("sig") or ""):
        return False
    flags = ""
    if os.environ.get("JANUS_CONTROL_CHECK", "1") != "0" and spec.get("ctl_url"):
        c2, b2, _ = fetch(spec["ctl_url"], spec.get("method") or "GET", spec.get("ctl_body") or "", spec.get("headers"))
        if c2 and _exists(spec, c2, b2, spec.get("ctl_sig") or ""):
            flags = "control"
    bodyf = hit_dir / f".body_c_{spec['slug']}"
    bodyf.write_bytes(body)
    score = 95 if spec.get("kind") == "json" else 75
    line = "\t".join([spec["name"], spec["profile"], str(score), spec.get("source") or "janus", flags, str(bodyf), str(code)])
    (hit_dir / f"c_{spec['slug']}").write_text(line + "\n")
    return True


def check(hit_dir: str) -> int:
    hd = Path(hit_dir)
    specs = []
    for f in sorted(hd.glob(".retry_*.json"))[:150]:
        try:
            specs.append(json.loads(f.read_text()))
        except (OSError, json.JSONDecodeError):
            pass
    found = recovered = 0
    with cf.ThreadPoolExecutor(WORKERS) as ex:
        for r in ex.map(lambda s: _check_one(s, hd), specs):
            if r is not None:
                recovered += 1
            if r:
                found += 1
    print(json.dumps({"retried": len(specs), "answered": recovered, "found": found}))
    return 0


# ---------------------------------------------------------------------------
#  repage: páginas de perfil con antibots o bloqueadas -> se reabren y se vuelven a analizar
# ---------------------------------------------------------------------------
def repage(path: str, user: str, outdir: str) -> int:
    from .uprofile import analyze, read_jsonl
    od = Path(outdir)
    od.mkdir(parents=True, exist_ok=True)
    profs = read_jsonl(path)
    todo = [i for i, p in enumerate(profs) if {"antibot", "page_blocked"} & set(p.get("flags") or [])][:60]

    def one(i):
        p = profs[i]
        code, body, _ = fetch(p["url"])
        if code == 0 or code in (403, 429, 503):
            return i, None
        f = od / f"page_{i}.html"
        f.write_bytes(body)
        q = dict(p)
        q["score"] = p.get("base_score", p.get("score", 60))
        q["flags"] = [x for x in p.get("flags") or [] if x not in ("antibot", "page_blocked", "404", "error_page")]
        q["fetched_code"] = str(code)
        q = analyze(q, str(f) if str(code).startswith("2") or code in (404, 410) else "", str(code), user)
        q.pop("fetched_code", None)
        q["flags"] = q["flags"] + ["cffi"]
        return i, q

    with cf.ThreadPoolExecutor(WORKERS) as ex:
        for i, q in ex.map(one, todo):
            if q is not None:
                profs[i] = q
    for p in profs:
        if p.get("verdict") != "none":
            print(json.dumps(p, ensure_ascii=False))
    return 0


def main(argv: list[str]) -> int:
    if argv[:1] == ["status"]:
        v = available()
        print(f"ok {v}" if v else "missing")
        return 0 if v else 1
    if not available():
        print("curl_cffi no está instalado (janus deps python)", file=sys.stderr)
        return 1
    if argv[:1] == ["check"] and len(argv) >= 2:
        return check(argv[1])
    if argv[:1] == ["repage"] and len(argv) >= 4:
        return repage(argv[1], argv[2], argv[3])
    print(__doc__, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
