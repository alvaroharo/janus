"""Ficha de resultados de una búsqueda de Janus, para la terminal.

  python -m janus_py.person_card <carpeta_de_la_búsqueda>

Los colores llegan por variables de entorno (C_CYN, C_VIO...) desde Bash, para que la
ficha use la misma paleta que el resto de la interfaz (o ninguna con --no-color).
"""
from __future__ import annotations

import json
import os
import re
import sys
import unicodedata
from collections import OrderedDict, defaultdict
from pathlib import Path

E = {k: os.environ.get(k, "") for k in ("C_RST", "C_BOLD", "C_DIM", "C_CYN", "C_BLU", "C_VIO", "C_MAG", "C_GRN",
                                         "C_YEL", "C_RED", "C_ORG", "C_WHT", "C_GRY", "C_TEA", "C_PNK",
                                         "B_GRN", "B_RED", "B_YEL", "B_CYN", "B_VIO", "B_GRY", "K_INK")}
R, B, G = E["C_RST"], E["C_BOLD"], E["C_GRY"]
W = max(36, min(74, int(os.environ.get("UI_BOX_W", "74") or 74)))
NW = 16 if W >= 60 else 11      # columna de la red social
KW = 16 if W >= 56 else 15      # columna de las etiquetas
ANSI = re.compile(r"\x1b\[[0-9;]*m")
_ZW = {0x200B, 0x200C, 0x200D, 0x2060, 0xFE0E, 0xFE0F}


def cw(c: str, nxt: str = "") -> int:
    """Columnas que ocupa un carácter en la terminal (emojis y CJK = 2, invisibles = 0)."""
    o = ord(c)
    if o in _ZW or unicodedata.combining(c) or unicodedata.category(c) in ("Cf", "Cc"):
        return 0
    if unicodedata.east_asian_width(c) in "WF" or 0x1F000 <= o <= 0x1FAFF or nxt == "\ufe0f":
        return 2
    return 1


def vw(s: str) -> int:
    s = ANSI.sub("", str(s))
    return sum(cw(c, s[i + 1] if i + 1 < len(s) else "") for i, c in enumerate(s))


def fit(s: str, n: int) -> str:
    """Recorta a n columnas visibles respetando los códigos de color (nunca parte uno)."""
    s = str(s).replace("\t", " ").replace("\r", " ").replace("\n", " ")
    if vw(s) <= n:
        return s
    outp, used, i = [], 0, 0
    while i < len(s):
        m = ANSI.match(s, i)
        if m:
            outp.append(m.group(0)); i = m.end(); continue
        c = s[i]
        w = cw(c, s[i + 1] if i + 1 < len(s) else "")
        if used + w > n - 1:
            break
        outp.append(c); used += w; i += 1
    return "".join(outp) + "…" + (R or "")


def cut(s: str, n: int) -> str:
    return fit(s, max(1, n))


def badge(bg: str, txt: str) -> str:
    return f"{E[bg]}{E['K_INK']}{B} {txt} {R}" if R else f"[{txt}]"


out: list[str] = []


def line(txt: str = ""):
    txt = fit(txt, W - 2)          # nada puede empujar el borde derecho
    pad = max(0, W - 1 - vw(txt))
    out.append(f"  {E['C_VIO']}│{R} {txt}{' ' * pad}{E['C_CYN']}│{R}")


def top(title: str):
    t = f" {title} "
    l = (W - vw(t)) // 2
    out.append(f"  {E['C_VIO']}╭{'─' * l}{R}{B}{E['C_WHT']}{t}{R}{E['C_CYN']}{'─' * (W - vw(t) - l)}╮{R}")


def bottom():
    out.append(f"  {E['C_VIO']}╰{'─' * W}╯{R}")


def section(title: str, color: str = "C_CYN"):
    out.append(f"  {G}├{'┄' * W}┤{R}")
    line(f"{E[color]}{B}◆ {title}{R}")


def kv(k: str, v, color: str = ""):
    if v in (None, "", [], {}):
        return
    if isinstance(v, bool):
        v = f"{E['C_GRN']}sí{R}" if v else f"{E['C_RED']}no{R}"
    elif isinstance(v, list):
        v = ", ".join(str(x) for x in v)
    line(f"  {G}{cut(k, KW):<{KW}}{R} {E[color] if color else ''}{cut(v, W - KW - 6)}{R if color else ''}")


def item(txt: str, mark: str = "•", color: str = "C_GRY"):
    line(f"  {E[color]}{mark}{R} {cut(txt, W - 6)}")


# ---------------------------------------------------------------------------
def load(run: Path):
    findings, status = [], []
    for d in sorted(p for p in run.iterdir() if p.is_dir()):
        st = d / "status.json"
        if st.exists():
            try:
                s = json.loads(st.read_text())
                reason = ""
                cl = d / "console.log"
                if cl.exists():
                    txt = ANSI.sub("", cl.read_text(errors="replace"))
                    m = re.search(r"Omitido: (.+)", txt) or re.search(r"\] (.+)$", txt.strip().splitlines()[-1] if txt.strip() else "")
                    if m and s.get("rc") not in (0,):
                        reason = m.group(1).strip()
                if (d / "skip_reason").exists():
                    reason = (d / "skip_reason").read_text(errors="replace").strip()
                s["reason"] = reason
                status.append(s)
            except json.JSONDecodeError:
                pass
        fj = d / "findings.jsonl"
        if fj.exists():
            for l in fj.read_text(errors="replace").splitlines():
                try:
                    findings.append(json.loads(l))
                except json.JSONDecodeError:
                    pass
    return findings, status


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__, file=sys.stderr)
        return 1
    run = Path(argv[0])
    findings, status = load(run)
    target = status[0]["target"] if status else run.name
    ttype = status[0]["target_type"] if status else "?"
    by = defaultdict(list)
    for f in findings:
        by[f["type"]].append(f)

    def uniq(t, key=lambda f: f["value"]):
        seen, res = set(), []
        for f in by.get(t, []):
            k = key(f)
            if k not in seen:
                seen.add(k)
                res.append(f)
        return res

    label = {"phone": "TELÉFONO", "email": "EMAIL", "username": "USUARIO"}.get(ttype, ttype.upper())
    when = run.name[:8]
    out.append("")
    top(f"FICHA · {label}")
    line(f"  {B}{E['C_WHT']}{cut(target, W - 30)}{R}   {G}{when[6:8]}/{when[4:6]}/{when[0:4]}{R}")

    # --- Teléfono
    ph = next((f["data"] for f in by.get("phone", []) if f.get("module") == "phone_lookup"), None)
    if ph:
        section("TELÉFONO", "C_GRN")
        if ph.get("note"):
            item(ph["note"], "▲", "C_YEL")
            kv("Número", ph.get("e164_guess"))
        else:
            kv("Internacional", ph.get("international"), "C_BOLD")
            kv("Nacional", ph.get("national"))
            kv("E.164", ph.get("e164"))
            kv("Válido", ph.get("valid"))
            kv("País", f"{ph.get('country_name') or ''} ({ph.get('region') or '?'})")
            if ph.get("location") and ph.get("location") != ph.get("country_name"):
                kv("Zona", ph.get("location"))
            kv("Tipo de línea", ph.get("line_type_es") or ph.get("line_type"))
            kv("Operador orig.", ph.get("carrier") or "no consta")
            kv("Zona horaria", ph.get("timezones"))
            if ph.get("default_region_used"):
                item(f"Sin prefijo: interpretado como número de {ph['default_region_used']} (cámbialo con JANUS_PHONE_REGION)", "i", "C_GRY")
        for f in by.get("note", []):
            if (f.get("data") or {}).get("tag") == "numverify":
                kv("NumVerify", f["value"].replace("NumVerify: ", ""))
        links = [f for f in by.get("url", []) if (f.get("data") or {}).get("tag") == "phone_link"]
        for grp, title in (("mensajeria", "Mensajería · ¿tiene cuenta? (ábrelo tú)"), ("presencia", "Presencia pública")):
            ls = [f for f in links if (f["data"].get("group") or "mensajeria") == grp]
            if ls:
                line(f"  {G}{title}{R}")
                for f in ls:
                    item(f"{cut(f['data'].get('service') or '', 11):<11} {f['value']}", "›", "C_TEA")

    # --- Email
    em = next((f["data"] for f in by.get("email", []) if f.get("module") == "email_validate"), None)
    smtp = next((f["data"] for f in by.get("email", []) if f.get("module") == "email_smtp"), None)
    if em or smtp:
        section("EMAIL", "C_GRN")
        if em:
            kv("Válido", em.get("valid"))
            kv("Recibe correo", em.get("accepts_mail"))
            kv("Tipo de buzón", em.get("mailbox_type"))
            kv("Proveedor", em.get("provider"))
            kv("Cuenta de rol", em.get("role_account"))
            kv("Formato", em.get("local_pattern"))
            for i in em.get("issues") or []:
                item(i, "▲", "C_YEL")
        if smtp:
            kv("Verificación SMTP", smtp.get("smtp_verdict"), "C_BOLD")

    # --- Identidad (nombres, ubicaciones, organizaciones, alias)
    people = uniq("person")
    locs = [f for f in uniq("location") if (f.get("data") or {}).get("source") != "phonenumbers"]
    orgs = uniq("organization")
    users = [f for f in uniq("username") if f["value"].lower() != str(target).lower()
             and (f.get("data") or {}).get("tag") != "linked_username"]
    emails = [f for f in uniq("email", key=lambda f: f["value"]) if f["value"] != target and f.get("module") not in ("email_validate", "email_smtp")]
    if people or locs or orgs or users or emails:
        section("IDENTIDAD", "C_VIO")
        for f in people:
            kv("Nombre", f"{f['value']}  {G}({f['data'].get('source', f['module'])}){R}")
        for f in locs:
            kv("Ubicación", f"{f['value']}  {G}({f['data'].get('source', f['module'])}){R}")
        for f in orgs:
            kv("Organización", f"{f['value']}  {G}({f['data'].get('source', f['module'])}){R}")
        for f in users:
            conf = f["data"].get("confidence")
            conf = {"high": "alta", "medium": "media", "low": "baja"}.get(conf, conf)
            kv("Alias", f"{f['value']}  {G}({f['data'].get('pivot') or f['data'].get('source', f['module'])}{', confianza ' + conf if conf else ''}){R}")
        for f in emails:
            kv("Email", f"{f['value']}  {G}({f['data'].get('source', f['module'])}){R}")

    # --- Perfiles y cuentas
    seenp, profiles = set(), []
    # Primero los del módulo de usuarios (llevan veredicto y datos); luego el resto sin repetir
    for f in sorted(by.get("social_profile", []), key=lambda f: f.get("module") != "username_check"):
        k = f["value"].rstrip("/").lower()
        if k not in seenp:
            seenp.add(k)
            profiles.append(f)
    accounts = [f for f in profiles if (f.get("data") or {}).get("tag") == "registered_account"]
    profiles = [f for f in profiles if f not in accounts]
    linked_p = [f for f in profiles if (f.get("data") or {}).get("via")]
    profiles = [f for f in profiles if f not in linked_p]
    WHY = {"control": "responde igual con un usuario inexistente", "antibot": "página antibots",
           "404": "el perfil da 404 al abrirlo", "error_page": "la página dice «no encontrado»",
           "same_page": "página idéntica a la de un usuario inexistente",
           "no_echo": "la página no menciona al usuario", "unreliable": "sitio poco fiable (falla a menudo)"}

    def score_of(d):
        sc = d.get("score")
        if sc is None:
            sc = {"high": 95, "medium": 70, "low": 40}.get(d.get("confidence"), 70)
        return int(sc)

    def show_profile(f):
        d = f.get("data") or {}
        sc = score_of(d)
        found = (d.get("verdict") or ("found" if sc >= 60 else "maybe")) == "found"
        mark, col = ("●", "C_GRN") if found and sc >= 85 else ("●", "C_BLU") if found else ("◐", "C_YEL")
        net = cut(d.get("network") or d.get("source") or "?", NW)
        grp = f" {E['C_MAG']}[G{d['group']}]{R}" if d.get("group") else ""
        item(f"{net:<{NW}} {E[col]}{sc:>3}%{R} {cut(f['value'], W - NW - 16 - (5 if grp else 0))}{grp}", mark, col)
        extra = [x for x in (d.get("display_name"), d.get("bio")) if x]
        if extra:
            line(f"      {G}{cut(' · '.join(extra), W - 8)}{R}")
        if not found:
            why = [WHY.get(x) for x in d.get("flags") or [] if WHY.get(x)]
            if why:
                line(f"      {E['C_YEL']}quizás:{R} {G}{cut(', '.join(why), W - 16)}{R}")

    def sort_key(f):
        d = f.get("data") or {}
        sc = score_of(d)
        return (0 if (d.get("verdict") or ("found" if sc >= 60 else "maybe")) == "found" else 1, -sc, str(d.get("network", "")).lower())

    if profiles:
        nmaybe = sum(1 for f in profiles if (f.get("data") or {}).get("verdict") == "maybe")
        section(f"PERFILES ENCONTRADOS ({len(profiles) - nmaybe}" + (f" + {nmaybe} quizás)" if nmaybe else ")"), "C_BLU")
        for f in sorted(profiles, key=sort_key):
            show_profile(f)
        srcs = sorted({src for f in profiles for src in ((f.get("data") or {}).get("sources") or [(f.get("data") or {}).get("source", "janus")])})
        line(f"  {G}● encontrado   ◐ quizás: compruébalo a mano   % confianza{R}")
        line(f"  {G}fuentes: {', '.join(srcs)}{R}")
    # Sitios que no respondieron: pueden faltar perfiles (no es un "no tiene cuenta")
    uc = next((s for s in status if s["module"] == "username_check" and s["rc"] == 0), None)
    uc_bad = [u for u in (uc or {}).get("unverified") or []]
    if uc_bad:
        if not profiles:
            section("PERFILES · SIN COMPROBAR DEL TODO", "C_YEL")
        for u in uc_bad:
            item(f"{u['source']}: {u.get('reason') or 'sin respuesta'} (puede haber perfiles sin detectar)", "▲", "C_YEL")

    groups = [f for f in by.get("note", []) if (f.get("data") or {}).get("tag") == "profile_group"]
    if groups:
        section(f"MISMA PERSONA, PROBABLEMENTE ({len(groups)} grupo{'s' if len(groups) > 1 else ''})", "C_MAG")
        for f in groups:
            d = f["data"]
            nets = [m["network"] + (f" ({m['username']})" if m.get("username") and m["username"].lower() != str(target).split("@")[0].lower() else "")
                    for m in d.get("members", [])]
            item(f"{B}G{d.get('group')}{R}  {', '.join(nets)}", "◆", "C_MAG")
            if d.get("reasons"):
                line(f"      {G}{cut(', '.join(d['reasons']), W - 8)}{R}")

    if linked_p:
        lus = OrderedDict()
        for f in linked_p:
            lus.setdefault((f["data"].get("username"), f["data"].get("via")), []).append(f)
        has_var = any(via == "variante" for (_, via) in lus)
        section(("USUARIOS ENLAZADOS Y VARIANTES" if has_var else "USUARIOS ENLAZADOS DESDE LAS BIOS") + f" ({len(lus)})", "C_TEA")
        for (lu, via), fs in lus.items():
            origin = "variante del nombre" if via == "variante" else f"enlazado desde {via}"
            line(f"  {E['C_TEA']}{B}{lu}{R}  {G}{origin} · {len(fs)} perfil(es){R}")
            for f in sorted(fs, key=sort_key)[:12]:
                show_profile(f)
    lu_none = [f for f in by.get("username", []) if (f.get("data") or {}).get("tag") == "linked_username"
               and not any((p.get("data") or {}).get("username") == f["value"] for p in linked_p)]
    if lu_none:
        if not linked_p:
            section("USUARIOS ENLAZADOS DESDE LAS BIOS", "C_TEA")
        for f in lu_none:
            line(f"  {E['C_TEA']}{B}{f['value']}{R}  {G}{f['data'].get('source')} · sin perfiles encontrados{R}")
    pdata = [f for f in by.get("note", []) if (f.get("data") or {}).get("tag") == "profile_data"]
    if pdata:
        section(f"DATOS EXTRAÍDOS DE LOS PERFILES ({len(pdata)})", "C_VIO")
        for f in pdata[:25]:
            item(f["value"], "›", "C_VIO")
    if accounts:
        section(f"CUENTAS REGISTRADAS CON ESTE EMAIL ({len(accounts)})", "C_BLU")
        names = sorted({f["data"].get("service", f["value"]) for f in accounts})
        for i in range(0, len(names), 3):
            line("  " + "".join(f"{E['C_BLU']}•{R} {cut(n, 20):<22}" for n in names[i:i + 3]))

    # --- GitHub
    gh = next((f["data"] for f in by.get("social_profile", []) if f.get("module") == "github_recon" and f["data"].get("login")), None)
    if gh:
        section("GITHUB", "C_TEA")
        kv("Perfil", f"https://github.com/{gh.get('login')}")
        kv("Nombre", gh.get("name"))
        kv("Empresa", gh.get("company"))
        kv("Ubicación", gh.get("location"))
        kv("Web", gh.get("blog"))
        kv("Bio", gh.get("bio"))
        kv("Repos / seg.", f"{gh.get('public_repos', 0)} / {gh.get('followers', 0)}")
        kv("Cuenta creada", (gh.get("created_at") or "")[:10])
        ce = [f["value"] for f in by.get("email", []) if (f.get("data") or {}).get("source") == "github_commits"]
        if ce:
            kv("Emails commits", sorted(set(ce)))
        keys = [f for f in by.get("hash", []) if (f.get("data") or {}).get("kind") in ("ssh_key_sha256", "gpg_key_id")]
        if keys:
            kv("Claves públicas", f"{len(keys)} (SSH/GPG)")

    # --- Filtraciones
    breaches = uniq("breach")
    pastes = [f for f in by.get("note", []) if (f.get("data") or {}).get("tag") == "paste"]
    ix = by.get("credential_leak", [])
    if breaches or pastes or ix:
        n = len(breaches) + len(pastes) + len(ix)
        section(f"FILTRACIONES ({n})", "C_RED")
        for f in sorted(breaches, key=lambda f: str(f["data"].get("breach_date") or ""), reverse=True):
            d = f["data"]
            fields = d.get("data_classes") or d.get("exposed_fields") or []
            pw = f"  {E['C_RED']}{B}contraseña expuesta{R}" if d.get("password_exposed") or any("assword" in str(x) for x in fields) else ""
            item(f"{B}{cut(f['value'], 28)}{R}  {G}{d.get('breach_date') or ''}  {d.get('source', '')}{R}{pw}", "▲", "C_RED")
            if fields:
                line(f"      {G}{cut(', '.join(str(x) for x in fields), W - 8)}{R}")
        for f in pastes:
            item(f["value"], "▲", "C_YEL")
        for f in ix[:10]:
            item(f"IntelX: {f['value']}", "▲", "C_YEL")
    lk = next((s for s in status if s["module"] == "leaks" and s["rc"] == 0), None)
    if not (breaches or pastes or ix) and lk:
        ok_src, bad = lk.get("checked") or [], lk.get("unverified") or []
        if ok_src and not bad:
            section("FILTRACIONES", "C_GRN")
            item(f"No aparece en: {', '.join(ok_src)}", "✔", "C_GRN")
        else:
            # Un fallo de red NO es un resultado limpio: se dice qué no se pudo comprobar
            section("FILTRACIONES · SIN COMPROBAR DEL TODO" if ok_src else "FILTRACIONES · NO SE PUDO COMPROBAR", "C_YEL")
            if ok_src:
                item(f"No aparece en: {', '.join(ok_src)}", "✔", "C_GRN")
            for u in bad:
                item(f"{u['source']}: no se pudo comprobar ({u.get('reason') or 'sin respuesta'})", "▲", "C_YEL")
    elif lk and lk.get("unverified"):
        for u in lk["unverified"]:
            item(f"{u['source']}: no se pudo comprobar ({u.get('reason') or 'sin respuesta'})", "▲", "C_YEL")

    # --- Búsquedas manuales
    dk = next((f for f in by.get("note", []) if (f.get("data") or {}).get("tag") == "dorks"), None)
    gl = [f for f in by.get("url", []) if str((f.get("data") or {}).get("tag", "")).startswith("dork_")]
    if dk or gl:
        section("BÚSQUEDAS EN BUSCADORES", "C_GRY")
        for f in gl[:10]:
            item(f"{cut(f['data'].get('title') or '', 30):<30} {f['value']}", "›", "C_TEA")
        if dk:
            idx = argv[1] if len(argv) > 1 else "1"
            kv("Preparadas", f"{dk['data'].get('count')} búsquedas  →  {E['C_BOLD']}janus dorks {idx}{R}")

    # --- Estado de los módulos
    partial = [s for s in status if s.get("rc") == 0 and s.get("unverified")]
    ok = [s for s in status if s.get("rc") == 0 and not s.get("unverified")]
    skipped = [s for s in status if s.get("rc") == 2]
    failed = [s for s in status if s.get("rc") not in (0, 2)]
    out.append(f"  {G}├{'┄' * W}┤{R}")
    parts = [f"{E['C_GRN']}✔ {len(ok)} correctos{R}"]
    if partial:
        parts.append(f"{E['C_YEL']}◐ {len(partial)} incompletos{R}")
    parts += [f"{E['C_YEL']}○ {len(skipped)} omitidos{R}", f"{E['C_RED']}✖ {len(failed)} errores{R}"]
    line("  " + "   ".join(parts) + f"   {G}{len(findings)} datos{R}")
    for s in partial:
        why = "; ".join(f"{u['source']}: {u.get('reason') or 'sin respuesta'}" for u in s["unverified"])
        line(f"  {E['C_YEL']}◐{R} {s['module']:<16} {G}{cut(why, W - 22)}{R}")
    for s in skipped:
        line(f"  {E['C_YEL']}○{R} {s['module']:<16} {G}{cut(s.get('reason') or '', W - 22)}{R}")
    for s in failed:
        why = "timeout" if s["rc"] in (124, 137) else (s.get("reason") or f"rc={s['rc']}")
        line(f"  {E['C_RED']}✖{R} {s['module']:<16} {G}{cut(why, W - 22)}{R}")
    bottom()
    line_hint = (f"  {G}Detalle completo: janus -v …  ·  historial: janus historial{R}" if W >= 62
                 else f"  {G}Más detalle: janus -v …{R}")
    out.append(line_hint)
    out.append("")
    sys.stderr.write("\n".join(out) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
