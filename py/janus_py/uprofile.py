"""Perfiles de usuario: unión, veredicto, datos del perfil, relación entre perfiles y usuarios enlazados.

  python -m janus_py.uprofile merge     <carpeta_hits>                         -> JSONL (un perfil por línea)
  python -m janus_py.uprofile enrich    <merged.jsonl> <bodies.tsv> <usuario> [vía]
  python -m janus_py.uprofile linked    <perfiles.jsonl> <usuario> [máximo]   -> "usuario<TAB>red" por línea
  python -m janus_py.uprofile avatars   <perfiles.jsonl>                       -> URLs de fotos a descargar
  python -m janus_py.uprofile correlate <perfiles.jsonl> <avatars.tsv> <grupos.json>

Bash hace todas las peticiones (proxy, Tor, ritmo, caché); aquí solo se analiza.

Veredicto (idea de Aliens Eye): cada perfil tiene una puntuación 0-100.
  >= 60 encontrado · 25-59 quizás · < 25 descartado
Topes: responde igual con un usuario inexistente -> 35 · página antibots -> 45 ·
la página del perfil da 404 -> 40 · la página dice "no encontrado" -> 20.
"""
from __future__ import annotations

import hashlib
import json
import re
import sys
import unicodedata
from html.parser import HTMLParser
from pathlib import Path


FOUND, MAYBE = 60, 25

# ---------------------------------------------------------------------------
#  Utilidades
# ---------------------------------------------------------------------------
def norm_url(u: str) -> str:
    u = (u or "").strip().lower()
    u = re.sub(r"^https?://", "", u)
    u = re.sub(r"^(www\.|m\.|mobile\.)", "", u)
    return u.split("#")[0].split("?")[0].rstrip("/")


def norm_net(n: str) -> str:
    return re.sub(r"[^a-z0-9]", "", (n or "").lower())


def norm_txt(s: str) -> str:
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def read_jsonl(path: str) -> list[dict]:
    res = []
    for l in Path(path).read_text(errors="replace").splitlines():
        try:
            res.append(json.loads(l))
        except json.JSONDecodeError:
            pass
    return res


def dump(items):
    for it in items:
        print(json.dumps(it, ensure_ascii=False))


def verdict(score: int) -> str:
    return "found" if score >= FOUND else "maybe" if score >= MAYBE else "none"


# ---------------------------------------------------------------------------
#  merge: une los aciertos de todas las fuentes sin duplicados
#  Línea de hit: red, url, puntuación, fuente, flags, fichero_cuerpo, código
# ---------------------------------------------------------------------------
def merge(hit_dir: str) -> int:
    rows = []
    for f in sorted(Path(hit_dir).glob("[!.]*")):
        for l in f.read_text(errors="replace").splitlines():
            p = l.split("\t")
            if len(p) < 3 or not p[1].startswith("http"):
                continue
            p += [""] * (7 - len(p))
            try:
                sc = int(p[2])
            except ValueError:
                sc = {"high": 95, "medium": 70, "low": 40}.get(p[2], 60)
            rows.append({"network": p[0], "url": p[1], "score": sc, "source": p[3] or "janus",
                         "flags": [x for x in p[4].split(",") if x], "body": p[5], "code": p[6]})
    groups: list[list[dict]] = []
    by_url: dict[str, int] = {}
    by_net: dict[str, int] = {}
    for r in rows:
        ku, kn = norm_url(r["url"]), norm_net(r["network"])
        i = by_url.get(ku, by_net.get(kn))
        if i is None:
            i = len(groups)
            groups.append([])
        groups[i].append(r)
        by_url[ku] = by_net[kn] = i
    out = []
    for g in groups:
        # Gana la fuente con mejor puntuación (y sin avisos); el cuerpo, el de la mejor que lo tenga
        g.sort(key=lambda r: (r["score"] - 30 * bool(r["flags"]), bool(r["body"])), reverse=True)
        best = dict(g[0])
        srcs = []
        for r in g:
            if r["source"] not in srcs:
                srcs.append(r["source"])
        if not best["body"]:
            withb = next((r for r in g if r["body"] and not r["flags"]), None)
            if withb:
                best["body"] = withb["body"]
        if not best["flags"] and len(srcs) > 1:
            best["score"] = min(98, best["score"] + 4 * (len(srcs) - 1))
        best["sources"] = srcs
        out.append(best)
    dump(out)
    return 0


# ---------------------------------------------------------------------------
#  Lectura de páginas de perfil
# ---------------------------------------------------------------------------
class _Page(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.meta: dict[str, str] = {}
        self.title = ""
        self.canonical = ""
        self.rel_me: list[str] = []
        self.jsonld: list[str] = []
        self._in_title = self._in_ld = False
        self._buf: list[str] = []

    def handle_starttag(self, tag, attrs):
        a = {k.lower(): (v or "") for k, v in attrs}
        if tag == "meta":
            k = (a.get("property") or a.get("name") or a.get("itemprop") or "").lower()
            if k and a.get("content") and k not in self.meta:
                self.meta[k] = a["content"].strip()
        elif tag == "title":
            self._in_title = True
        elif tag == "link":
            rel = a.get("rel", "").lower().split()
            if "canonical" in rel:
                self.canonical = a.get("href", "")
            if "me" in rel and a.get("href"):
                self.rel_me.append(a["href"])
        elif tag == "a" and "me" in a.get("rel", "").lower().split() and a.get("href"):
            self.rel_me.append(a["href"])
        elif tag == "script" and "ld+json" in a.get("type", "").lower():
            self._in_ld, self._buf = True, []

    def handle_endtag(self, tag):
        if tag == "title":
            self._in_title = False
        elif tag == "script" and self._in_ld:
            self._in_ld = False
            self.jsonld.append("".join(self._buf))

    def handle_data(self, data):
        if self._in_title and len(self.title) < 300:
            self.title += data
        if self._in_ld:
            self._buf.append(data)


ANTIBOT = re.compile(
    r"<title>[^<]{0,60}(just a moment|attention required|access denied|acceso denegado|security check|"
    r"are you a robot|robot check|captcha|ddos-guard|verify you are human|one more step)|"
    r"cf-chl-|cf_chl_opt|px-captcha|request unsuccessful\. incapsula incident|<div id=\"challenge-", re.I)
ERRPAGE = re.compile(
    r"(page not found|not found|404|no encontrad|doesn.t exist|does not exist|no existe|user not found|"
    r"profile not found|account suspended|cuenta suspendida|this account doesn|isn.t available|unavailable)", re.I)
GENERIC_BIO = re.compile(
    r"(sign up|log ?in|create an? account|join .{0,40} today|regístrate|inicia sesión|download the app|"
    r"the world.s|official site|cookies)", re.I)
BAD_IMG = re.compile(r"(logo|default|placeholder|blank|og[-_]?image|social[-_]?preview|share|banner|"
                     r"favicon|apple-touch|/static/|/assets/|sprite|no[-_]?avatar|anonymous)", re.I)
URL_RE = re.compile(r"https?://[^\s\"'<>)\]]+")

# Claves habituales en las APIs JSON de perfiles
J_NAME = ("display_name", "displayName", "full_name", "fullName", "fullname", "name", "realname", "real_name", "nickname", "title")
J_BIO = ("bio", "description", "about", "summary", "headline", "status", "signature", "about_me")
J_AVATAR = ("avatar_url", "avatarUrl", "avatar", "profile_image_url", "profile_image_url_https", "profile_pic_url",
            "profile_pic_url_hd", "picture", "image", "icon_img", "avatarfull", "photo", "avatar_template")
J_LINKS = ("blog", "website", "homepage", "external_url", "website_url", "web", "site", "links", "sameAs")


def _json_meta(obj) -> dict:
    if isinstance(obj, list):
        obj = next((x for x in obj if isinstance(x, dict)), {})
    if not isinstance(obj, dict):
        return {}
    flat = dict(obj)
    for k in ("data", "user", "profile", "player", "account", "result", "item"):
        v = obj.get(k)
        if isinstance(v, dict):
            flat = {**v, **{kk: vv for kk, vv in flat.items() if not isinstance(vv, dict)}}
            break
        if isinstance(v, list) and v and isinstance(v[0], dict):
            flat = {**v[0], **flat}
            break

    def first(keys):
        for k in keys:
            v = flat.get(k)
            if isinstance(v, str) and v.strip():
                return v.strip()
            if isinstance(v, dict):  # p.ej. {"url": ...}
                for kk in ("url", "href", "large", "medium", "small"):
                    if isinstance(v.get(kk), str) and v[kk].strip():
                        return v[kk].strip()
        return ""

    links = []
    for k in J_LINKS:
        v = flat.get(k)
        if isinstance(v, str) and v.startswith("http"):
            links.append(v)
        elif isinstance(v, list):
            links += [x for x in v if isinstance(x, str) and x.startswith("http")]
    for k, base in (("twitter_username", "https://x.com/"), ("twitter", "https://x.com/"), ("instagram", "https://instagram.com/"),
                    ("github", "https://github.com/"), ("telegram", "https://t.me/")):
        v = flat.get(k)
        if isinstance(v, str) and re.fullmatch(r"@?[A-Za-z0-9_.]{2,40}", v.strip()):
            links.append(base + v.strip().lstrip("@"))
    av = first(J_AVATAR)
    if "{size}" in av:
        av = av.replace("{size}", "120")
    if av.startswith("/"):
        av = ""
    return {"name": first(J_NAME), "bio": first(J_BIO), "avatar": av if av.startswith("http") else "", "links": links}


def _jsonld_person(blobs: list[str]) -> dict:
    for b in blobs:
        try:
            data = json.loads(b)
        except json.JSONDecodeError:
            continue
        stack = data if isinstance(data, list) else [data]
        while stack:
            x = stack.pop()
            if isinstance(x, dict):
                t = x.get("@type")
                t = " ".join(t) if isinstance(t, list) else str(t or "")
                if "Person" in t or "ProfilePage" in t:
                    ent = x.get("mainEntity") if isinstance(x.get("mainEntity"), dict) else x
                    img = ent.get("image")
                    if isinstance(img, dict):
                        img = img.get("url") or img.get("contentUrl")
                    same = ent.get("sameAs") or []
                    return {"name": ent.get("name") or ent.get("alternateName") or "", "bio": ent.get("description") or "",
                            "avatar": img if isinstance(img, str) else "",
                            "links": [same] if isinstance(same, str) else [s for s in same if isinstance(s, str)]}
                stack += [v for v in x.values() if isinstance(v, (dict, list))]
            elif isinstance(x, list):
                stack += x
    return {}


def _clean_name(t: str, net: str) -> str:
    t = re.sub(r"\s*[\(\[]@?[^)\]]{1,40}[\)\]]\s*", " ", t or "")          # "John (@jd)"
    t = re.split(r"\s+[|·•–—-]\s+|\s+on\s+|\s+en\s+|'s profile|’s profile", t)[0]
    t = re.sub(r"(?i)^(profile of|perfil de|user|usuario)\s*:?\s*", "", t).strip(" -|:·")
    if not t or norm_net(t) == norm_net(net) or len(t) > 60:
        return ""
    return t


def analyze(p: dict, body_path: str, code: str, user: str) -> dict:
    """Puntuación final + datos del perfil a partir del cuerpo de la página o de la API."""
    p = dict(p)
    p["flags"] = list(p.get("flags") or [])
    p.setdefault("base_score", p.get("score"))   # antes de topes (para un segundo intento)
    CAPS = {"control": 35,      # la web también "encuentra" a un usuario que no existe
            "same_page": 35,    # la página es igual a la de un usuario que no existe
            "no_echo": 45,      # sitio comprobado solo por código y la página no menciona al usuario
            "unreliable": 45}   # el sitio falla la prueba de control a menudo (reputación)
    for fl, cap in CAPS.items():
        if fl in p["flags"]:
            p["score"] = min(p["score"], cap)
    meta = {"name": "", "bio": "", "avatar": "", "links": []}
    raw = ""
    if body_path and Path(body_path).is_file():
        data = Path(body_path).read_bytes()
        if body_path.endswith(".gz"):
            import gzip
            try:
                data = gzip.decompress(data)
            except (OSError, EOFError):
                data = b""
        raw = data[:600_000].decode("utf-8", "replace")
    if p.get("fetched_code") in ("404", "410"):
        p["score"] = min(p["score"], 40)
        p["flags"].append("404")
    txt = raw.lstrip()
    if txt[:1] in "{[":
        try:
            meta = {**meta, **{k: v for k, v in _json_meta(json.loads(txt)).items() if v}}
        except json.JSONDecodeError:
            pass
    elif re.search(r"<(html|head|title|meta)\b", raw[:20000], re.I):
        pg = _Page()
        try:
            pg.feed(raw)
        except Exception:  # HTML roto: se usa lo que se haya podido leer
            pass
        title = re.sub(r"\s+", " ", pg.title).strip()
        if ANTIBOT.search(raw[:60000]):
            p["score"] = min(p["score"], 45)
            p["flags"].append("antibot")
        elif ERRPAGE.search(title):
            p["score"] = min(p["score"], 20)
            p["flags"].append("error_page")
        else:
            ul = user.lower()
            spots = [title, pg.meta.get("og:title", ""), pg.meta.get("twitter:title", ""), pg.canonical, pg.meta.get("og:url", "")]
            if p["score"] < 95 and any(ul in s.lower() for s in spots if s):
                p["score"] = min(98, p["score"] + 8)
                p["flags"].append("user_in_title")
            if "profile" in pg.meta.get("og:type", "").lower():
                p["score"] = min(98, p["score"] + 4)
        ld = _jsonld_person(pg.jsonld)
        if ld:
            p["score"] = min(98, p["score"] + 4)
        name = ld.get("name") or _clean_name(pg.meta.get("og:title") or pg.meta.get("twitter:title") or "", p.get("network", ""))
        bio = ld.get("bio") or pg.meta.get("og:description") or pg.meta.get("description") or pg.meta.get("twitter:description") or ""
        if GENERIC_BIO.search(bio):
            bio = ""
        avatar = ld.get("avatar") or pg.meta.get("og:image") or pg.meta.get("twitter:image") or ""
        meta = {"name": name, "bio": bio, "avatar": avatar, "links": (ld.get("links") or []) + pg.rel_me}
    if meta["avatar"] and (BAD_IMG.search(meta["avatar"]) or not meta["avatar"].startswith("http")):
        meta["avatar"] = ""
    bio = re.sub(r"\s+", " ", str(meta.get("bio") or "")).strip()
    links = list(dict.fromkeys([*meta.get("links", []), *URL_RE.findall(bio)]))
    own = norm_url(p["url"]).split("/")[0]
    links = [l.rstrip(".,;") for l in links if isinstance(l, str) and norm_url(l).split("/")[0] != own][:15]
    p.update({"name": str(meta.get("name") or "").strip()[:80], "bio": bio[:240], "avatar": meta["avatar"], "links": links})
    p["verdict"] = verdict(p["score"])
    return p


def enrich(merged: str, bodies_tsv: str, user: str, via: str = "") -> int:
    fetched = {}
    if bodies_tsv and Path(bodies_tsv).is_file():
        for l in Path(bodies_tsv).read_text(errors="replace").splitlines():
            q = l.split("\t")
            if len(q) >= 3:
                fetched[q[0]] = (q[1], q[2])
    res = []
    for p in read_jsonl(merged):
        p["username"] = user
        if via:
            p["via"] = via
        body, code = p.get("body", ""), p.get("code", "")
        if not body and p["url"] in fetched:
            body, code = fetched[p["url"]]
            p["fetched_code"] = code
            if code in ("403", "429", "503"):
                p.setdefault("flags", []).append("page_blocked")   # no se pudo abrir: sin verificar
            if not code.startswith("2"):
                body = body if code in ("404", "410") else ""
        p = analyze(p, body, code, user)
        p.pop("fetched_code", None)
        if p["verdict"] != "none":
            res.append(p)
    dump(res)
    return 0


# ---------------------------------------------------------------------------
#  linked: usuarios distintos enlazados desde las bios (para seguirlos)
# ---------------------------------------------------------------------------
HANDLE_URL = re.compile(
    r"(?:https?://)?(?:www\.|m\.)?(?:twitter\.com|x\.com|instagram\.com|github\.com|gitlab\.com|t\.me|telegram\.me|"
    r"twitch\.tv|keybase\.io|tiktok\.com/@|youtube\.com/@|medium\.com/@|reddit\.com/u(?:ser)?|linkedin\.com/in|"
    r"facebook\.com|threads\.net/@|bsky\.app/profile|codeberg\.org|pinterest\.com|soundcloud\.com|vk\.com)/?@?([A-Za-z0-9_.-]{2,40})",
    re.I)
BIO_AT = re.compile(r"(?<![\w.@/])@([A-Za-z0-9_][A-Za-z0-9_.]{1,29})(?![\w@]|\.[a-z]{2,})")
RESERVED = {"home", "explore", "about", "login", "share", "intent", "hashtag", "p", "watch", "channel", "c", "user", "u",
            "settings", "search", "i", "help", "privacy", "terms", "tos", "status", "pages", "groups", "events", "profile",
            "joinchat", "s", "in", "company", "jobs", "marketplace", "gaming", "notifications", "messages", "bsky.social"}


def linked(path: str, user: str, maximum: int = 3) -> int:
    cnt: dict[str, list] = {}
    ul = user.lower()
    for p in read_jsonl(path):
        if p.get("verdict") != "found" or p.get("via"):
            continue
        srcs = list(p.get("links") or []) + [p.get("bio") or ""]
        cands = []
        for s in srcs:
            cands += HANDLE_URL.findall(s)
        cands += BIO_AT.findall(p.get("bio") or "")
        for c in cands:
            c = c.strip(".-_/").rstrip(".")
            if len(c) < 3 or c.lower() == ul or c.lower() in RESERVED or not re.fullmatch(r"[A-Za-z0-9._-]{3,40}", c):
                continue
            key = c.lower()
            cnt.setdefault(key, [c, []])
            if p["network"] not in cnt[key][1]:
                cnt[key][1].append(p["network"])
    best = sorted(cnt.values(), key=lambda v: -len(v[1]))[:maximum]
    for name, nets in best:
        print(f"{name}\t{', '.join(nets)}")
    return 0


def avatars(path: str) -> int:
    seen = set()
    for p in read_jsonl(path):
        a = p.get("avatar")
        if a and a not in seen:
            seen.add(a)
            print(a)
    return 0


# ---------------------------------------------------------------------------
#  correlate: agrupa perfiles que probablemente son de la misma persona
# ---------------------------------------------------------------------------
STOP = set("the and for with from that this you your are about the los las del con por para una uno que mas mis sus".split())


def _img_hashes(path: str) -> tuple[str, int | None]:
    b = Path(path).read_bytes()
    if len(b) < 200:
        return "", None
    sha = hashlib.sha256(b).hexdigest()
    try:  # dHash 64 bits: la misma foto aunque esté redimensionada o recomprimida
        from PIL import Image
        im = Image.open(path).convert("L").resize((9, 8))
        px = list(im.getdata())
        h = 0
        for r in range(8):
            for c in range(8):
                h = (h << 1) | (px[r * 9 + c] > px[r * 9 + c + 1])
        return sha, h
    except Exception:
        return sha, None


def correlate(path: str, avatars_tsv: str, groups_out: str) -> int:
    profs = read_jsonl(path)
    users = {(p.get("username") or "").lower() for p in profs}
    files = {}
    if avatars_tsv and Path(avatars_tsv).is_file():
        for l in Path(avatars_tsv).read_text(errors="replace").splitlines():
            q = l.split("\t")
            if len(q) >= 2 and Path(q[1]).is_file():
                files[q[0]] = _img_hashes(q[1])
    feats = []
    for p in profs:
        sha, dh = files.get(p.get("avatar") or "", ("", None))
        nm = norm_txt(p.get("name") or "")
        if nm.replace(" ", "") in {u.replace(".", "").replace("_", "").replace("-", "") for u in users} or len(nm) < 4:
            nm = ""
        bio = {w for w in norm_txt(p.get("bio") or "").split() if len(w) > 2 and w not in STOP}
        links = {norm_url(l) for l in p.get("links") or [] if norm_url(l).count("/") >= 1 or "." in norm_url(l)}
        feats.append({"sha": sha, "dh": dh, "name": nm, "bio": bio, "links": links, "url": norm_url(p["url"])})

    parent = list(range(len(profs)))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    reasons: dict[tuple, list] = {}
    for i in range(len(profs)):
        for j in range(i + 1, len(profs)):
            a, b = feats[i], feats[j]
            if norm_net(profs[i]["network"]) == norm_net(profs[j]["network"]):
                continue
            w, why = 0.0, []
            if a["sha"] and a["sha"] == b["sha"]:
                w += 3; why.append("misma foto")
            elif a["dh"] is not None and b["dh"] is not None and bin(a["dh"] ^ b["dh"]).count("1") <= 6:
                w += 3; why.append("foto casi idéntica")
            if a["url"] in b["links"] or b["url"] in a["links"]:
                w += 3; why.append("se enlazan entre sí")
            shared = (a["links"] & b["links"]) - {""}
            if shared:
                w += 2.5; why.append("enlazan a " + sorted(shared)[0][:40])
            if a["name"] and a["name"] == b["name"]:
                w += 2 if " " in a["name"] else 1; why.append(f"mismo nombre «{profs[i].get('name')}»")
            if len(a["bio"]) >= 3 and len(b["bio"]) >= 3:
                jac = len(a["bio"] & b["bio"]) / len(a["bio"] | b["bio"])
                if jac >= 0.5:
                    w += 1.5 if jac < 0.8 else 2.5; why.append("bio parecida" if jac < 0.8 else "misma bio")
            if w >= 3:
                parent[find(i)] = find(j)
                reasons[(i, j)] = why
    comp: dict[int, list] = {}
    for i in range(len(profs)):
        comp.setdefault(find(i), []).append(i)
    groups = [m for m in comp.values() if len(m) > 1]
    groups.sort(key=len, reverse=True)
    gout = []
    for gid, members in enumerate(groups, 1):
        why = []
        for (i, j), r in reasons.items():
            if i in members and j in members:
                why += [x for x in r if x not in why]
        for i in members:
            profs[i]["group"] = gid
        gout.append({"id": gid, "members": [{"network": profs[i]["network"], "url": profs[i]["url"],
                                             "username": profs[i].get("username")} for i in members], "reasons": why})
    Path(groups_out).write_text(json.dumps(gout, ensure_ascii=False))
    dump(profs)
    return 0


def main(argv: list[str]) -> int:
    try:
        if argv[:1] == ["merge"] and len(argv) >= 2:
            return merge(argv[1])
        if argv[:1] == ["enrich"] and len(argv) >= 4:
            return enrich(argv[1], argv[2], argv[3], argv[4] if len(argv) > 4 else "")
        if argv[:1] == ["linked"] and len(argv) >= 3:
            return linked(argv[1], argv[2], int(argv[3]) if len(argv) > 3 else 3)
        if argv[:1] == ["avatars"] and len(argv) >= 2:
            return avatars(argv[1])
        if argv[:1] == ["correlate"] and len(argv) >= 4:
            return correlate(argv[1], argv[2], argv[3])
    except FileNotFoundError as e:
        print(f"uprofile: {e}", file=sys.stderr)
        return 1
    print(__doc__, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
