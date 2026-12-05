#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/utils.sh
#  Detección/validación de objetivos, cliente HTTP (caché, rate-limit, proxy,
#  Tor, rotación de UA, reintentos), registro de hallazgos y puente Python.
# =============================================================================
[[ -n "${_JANUS_UTILS_LOADED:-}" ]] && return 0
_JANUS_UTILS_LOADED=1

# -----------------------------------------------------------------------------
#  VALIDADORES
# -----------------------------------------------------------------------------
readonly RE_IPV4='^((25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$'
readonly RE_DOMAIN='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$'
readonly RE_EMAIL='^[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$'
readonly RE_URL='^(https?|ftp)://[^[:space:]/?#]+([/?#][^[:space:]]*)?$'
readonly RE_PHONE='^\+?[0-9][0-9 ().-]{6,20}[0-9]$'
readonly RE_ASN='^(AS|as)?[0-9]{1,10}$'
readonly RE_USERNAME='^[A-Za-z0-9._-]{2,40}$'

is_ipv4()   { [[ "$1" =~ $RE_IPV4 ]]; }
is_ipv6()   { [[ "$1" == *:* && "$1" =~ ^[0-9A-Fa-f:.]+$ ]] && python3 -c 'import ipaddress,sys; ipaddress.IPv6Address(sys.argv[1])' "$1" 2>/dev/null; }
is_ip()     { is_ipv4 "$1" || is_ipv6 "$1"; }
is_cidr()   { [[ "$1" == */* ]] && python3 -c 'import ipaddress,sys; ipaddress.ip_network(sys.argv[1], strict=False)' "$1" 2>/dev/null; }
is_domain() { local d="${1,,}"; d="${d%.}"; (( ${#d} <= 253 )) && [[ "$d" =~ $RE_DOMAIN ]]; }
is_email()  { [[ "$1" =~ $RE_EMAIL ]]; }
is_url()    { [[ "$1" =~ $RE_URL ]]; }
is_asn()    { [[ "$1" =~ ^(AS|as)[0-9]{1,10}$ ]]; }
is_phone()  { [[ "$1" =~ $RE_PHONE ]] && local digits="${1//[^0-9]/}" && (( ${#digits} >= 7 && ${#digits} <= 15 )); }
is_hash()   { [[ "$1" =~ ^[A-Fa-f0-9]{32}$|^[A-Fa-f0-9]{40}$|^[A-Fa-f0-9]{64}$|^[A-Fa-f0-9]{128}$ ]]; }
is_private_ip() {
    python3 -c 'import ipaddress,sys; sys.exit(0 if ipaddress.ip_address(sys.argv[1]).is_private else 1)' "$1" 2>/dev/null
}

hash_type() {
    case "${#1}" in 32) echo md5 ;; 40) echo sha1 ;; 64) echo sha256 ;; 128) echo sha512 ;; *) echo unknown ;; esac
}

# Detecta el tipo de objetivo. Orden importante (de más a menos específico).
# Janus investiga personas: teléfono, email o nombre de usuario
detect_target_type() {
    local t="$1"
    if   is_email "$t";   then echo email
    elif is_phone "$t";   then echo phone
    elif [[ "$t" =~ $RE_USERNAME ]]; then echo username
    else echo unknown
    fi
}

# Normaliza un objetivo según su tipo
normalize_target() {
    local t="$1" type="$2"
    case "$type" in
        domain) t="${t,,}"; t="${t%.}"; t="${t#www.}" ;;
        email)  t="${t,,}" ;;
        asn)    t="${t^^}"; [[ "$t" == AS* ]] || t="AS$t" ;;
        # +34600… y 0034600… -> E.164. Sin prefijo se deja el número nacional:
        # phone_lookup lo interpreta con JANUS_PHONE_REGION (ES por defecto)
        phone)  local p="${t//[^0-9+]/}"; [[ "$p" == 00* ]] && p="+${p#00}"; t="$p" ;;
        hash)   t="${t,,}" ;;
        file)   t="$(readlink -f -- "$t")" ;;
    esac
    printf '%s' "$t"
}

domain_from_url()   { local u="${1#*://}"; u="${u%%[/?#]*}"; u="${u##*@}"; u="${u%%:*}"; printf '%s' "${u,,}"; }
domain_from_email() { printf '%s' "${1##*@}" | tr '[:upper:]' '[:lower:]'; }

# Dominio registrable (aproximación; en fase Python se usará la Public Suffix List)
registrable_domain() {
    local d="${1,,}" IFS=. parts n
    read -ra parts <<<"$d"; n=${#parts[@]}
    (( n <= 2 )) && { printf '%s' "$d"; return; }
    local sld="${parts[n-2]}.${parts[n-1]}"
    if [[ "$sld" =~ ^(co|com|net|org|gov|edu|ac|gob|nom|ltd|plc|mil)\.[a-z]{2}$ ]]; then
        printf '%s.%s' "${parts[n-3]}" "$sld"
    else
        printf '%s' "$sld"
    fi
}

# -----------------------------------------------------------------------------
#  CLIENTE HTTP
# -----------------------------------------------------------------------------
_ua_pick() {
    if [[ "$JANUS_UA_MODE" == "rotate" && -s "$JANUS_SHARE/user_agents.txt" ]]; then
        shuf -n1 "$JANUS_SHARE/user_agents.txt"
    else
        printf '%s' "$JANUS_UA_FIXED"
    fi
}

# Espera lo necesario para respetar JANUS_RATE_DELAY por host (seguro entre procesos)
_rate_wait() {
    local host="$1" f lock
    [[ "$JANUS_RATE_DELAY" == "0" ]] && return 0
    f="$JANUS_CACHE_DIR/rate/$(slugify "$host")"
    lock="$f.lock"
    (
        flock -w 60 9 || exit 0
        local last now wait
        last="$(cat "$f" 2>/dev/null || echo 0)"
        now="$(date +%s.%N)"
        wait="$(awk -v l="$last" -v n="$now" -v d="$JANUS_RATE_DELAY" 'BEGIN{w=(l+d)-n; if(w>0) printf "%.3f", w; else print 0}')"
        [[ "$wait" != "0" ]] && sleep "$wait"
        date +%s.%N >"$f"
    ) 9>"$lock"
}

_curl_base_opts() {
    local -n _o="$1"
    _o=(-sS -L --max-redirs 5 --compressed
        --connect-timeout "$(( JANUS_TIMEOUT < 10 ? JANUS_TIMEOUT : 10 ))"
        --max-time "$JANUS_TIMEOUT"
        --retry "$JANUS_RETRIES" --retry-delay 1 --retry-connrefused
        --retry-max-time "$(( JANUS_TIMEOUT * 2 ))"   # sin esto curl obedece Retry-After (¡horas!)
        -A "$(_ua_pick)")
    if (( JANUS_USE_TOR )); then
        _o+=(--proxy "$JANUS_TOR_PROXY")
    elif [[ -n "$JANUS_PROXY" ]]; then
        _o+=(--proxy "$JANUS_PROXY")
    fi
}

# Valor entre comillas para un fichero de configuración de curl (-K)
_curl_q() {
    local v="$1"
    v="${v//\\/\\\\}"; v="${v//\"/\\\"}"
    v="${v//$'\n'/\\n}"; v="${v//$'\r'/\\r}"; v="${v//$'\t'/\\t}"
    printf '"%s"' "$v"
}

# _redact TEXTO: lo deja listo para el log, sin secretos (parámetros tipo key/token de la URL
# y cualquier API key cargada, esté donde esté)
_redact() {
    local s="$1" k v
    s="$(sed -E 's/([?&](access_key|api_?key|apikey|key|token|access_token|secret|password|pass|auth|cx|sig|signature)=)[^&#[:space:]]*/\1***/Ig' <<<"$s")"
    if declare -p APIKEYS &>/dev/null; then
        for k in "${!APIKEYS[@]}"; do
            v="${APIKEYS[$k]}"; (( ${#v} >= 6 )) && s="${s//"$v"/***}"
        done
    fi
    printf '%s' "$s"
}

# http_fetch METHOD URL OUTFILE [args curl extra...]
# Escribe el cuerpo en OUTFILE e imprime el código HTTP en stdout. Devuelve 0 si 2xx.
# La URL, las cabeceras, los datos y el proxy van a curl por stdin (-K -), no como
# argumentos: así las API keys no aparecen en la lista de procesos (ps, /proc).
http_fetch() {
    local method="$1" url="$2" out="$3"; shift 3
    local host code opts=() key cdir use_cache=0
    host="$(domain_from_url "$url")"

    # Modo pruebas: respuestas simuladas (tests/fixtures/mock.map: regex<TAB>fichero[<TAB>código[<TAB>-[<TAB>espera]]])
    if [[ -n "${JANUS_MOCK_DIR:-}" ]]; then
        local re file mcode _meff msleep
        while IFS=$'\t' read -r re file mcode _meff msleep; do
            [[ -z "$re" || "$re" == \#* ]] && continue
            if [[ "$url" =~ $re ]]; then
                [[ -n "$msleep" ]] && sleep "$msleep"
                cp -f "$JANUS_MOCK_DIR/$file" "$out"; code="${mcode:-200}"
                log_file "HTTP MOCK $method $(_redact "$url") -> $code ($file)" DEBUG
                printf '%s' "$code"; [[ "$code" == 2* ]]; return
            fi
        done <"$JANUS_MOCK_DIR/mock.map"
        : >"$out"
        printf '404'; return 1
    fi

    # Caché solo para GET
    if [[ "$method" == "GET" ]] && (( JANUS_USE_CACHE )); then
        use_cache=1
        key="$(printf '%s\0' "$method" "$url" "$@" | sha256sum | cut -c1-40)"
        cdir="$JANUS_CACHE_DIR/http/${key:0:2}"
        if [[ -f "$cdir/$key.body" && -f "$cdir/$key.code" ]]; then
            local age=$(( $(now_epoch) - $(stat -c %Y "$cdir/$key.code") ))
            if (( age < JANUS_CACHE_TTL )); then
                cp -f "$cdir/$key.body" "$out"
                code="$(<"$cdir/$key.code")"
                log_file "HTTP CACHE $method $(_redact "$url") -> $code" DEBUG
                printf '%s' "$code"
                [[ "$code" == 2* ]]; return
            fi
        fi
    fi

    _rate_wait "$host"
    _curl_base_opts opts
    # Separa lo sensible (va por stdin) del resto (va como argumento)
    local cfg plain=() all=("${opts[@]}" "$@") i=0 a name
    cfg="url = $(_curl_q "$url")"$'\n'
    while (( i < ${#all[@]} )); do
        a="${all[i]}"; name=""
        case "$a" in
            -H|--header)      name=header ;;
            -d|--data)        name=data ;;
            --data-raw)       name=data-raw ;;
            --data-binary)    name=data-binary ;;
            -x|--proxy)       name=proxy ;;
            -A|--user-agent)  name=user-agent ;;
            -u|--user)        name=user ;;
            -b|--cookie)      name=cookie ;;
        esac
        if [[ -n "$name" ]] && (( i + 1 < ${#all[@]} )); then
            cfg+="$name = $(_curl_q "${all[i+1]}")"$'\n'; (( i += 2 ))
        else
            plain+=("$a"); (( i++ ))
        fi
    done
    code="$(curl -K - "${plain[@]}" -X "$method" -o "$out" -w '%{http_code}' 2>"$out.err" <<<"$cfg")" || true
    [[ -z "$code" || "$code" == "000" ]] && {
        log_file "HTTP ERROR $method $(_redact "$url"): $(_redact "$(head -c 300 "$out.err" 2>/dev/null)")" WARN
        code="000"
    }
    rm -f "$out.err"
    log_file "HTTP $method $(_redact "$url") -> $code" DEBUG

    if (( use_cache )) && [[ "$code" == 2* ]]; then
        mkdir -p "$cdir" && cp -f "$out" "$cdir/$key.body" && printf '%s' "$code" >"$cdir/$key.code"
    fi
    printf '%s' "$code"
    [[ "$code" == 2* ]]
}

# http_get URL [args curl...] -> cuerpo por stdout; rc!=0 si no es 2xx
http_get() {
    local url="$1"; shift
    local tmp rc
    tmp="$(mktemp "$JANUS_TMP/http.XXXXXX")"
    http_fetch GET "$url" "$tmp" "$@" >/dev/null; rc=$?
    cat "$tmp"; rm -f "$tmp"
    return $rc
}

# http_json URL [args curl...]: petición GET SIN subshell; deja el código en HTTP_CODE y el
# cuerpo en HTTP_BODY. Para módulos que necesitan distinguir "no existe" de "no se pudo saber".
http_json() {
    local url="$1"; shift
    local tmp; tmp="$(mktemp "$JANUS_TMP/http.XXXXXX")"
    HTTP_CODE="$(http_fetch GET "$url" "$tmp" "$@")"
    HTTP_BODY="$(cat "$tmp" 2>/dev/null)"; rm -f "$tmp"
    [[ "$HTTP_CODE" == 2* ]]
}

# http_reason CÓDIGO -> motivo legible cuando una respuesta no permite saber el resultado
http_reason() {
    case "${1:-000}" in
        000|"") echo "sin conexión" ;;
        401)    echo "clave no válida (401)" ;;
        402)    echo "requiere pago o créditos (402)" ;;
        403)    echo "acceso bloqueado (403)" ;;
        429)    echo "límite de peticiones (429)" ;;
        5??)    echo "error del servidor ($1)" ;;
        *)      echo "respuesta inesperada ($1)" ;;
    esac
}

# http_post URL DATA [args curl...]
http_post() {
    local url="$1" data="$2"; shift 2
    local tmp rc
    tmp="$(mktemp "$JANUS_TMP/http.XXXXXX")"
    http_fetch POST "$url" "$tmp" --data-raw "$data" "$@" >/dev/null; rc=$?
    cat "$tmp"; rm -f "$tmp"
    return $rc
}

# http_code URL -> solo el código de estado (útil para comprobar existencia de perfiles)
http_code() {
    local url="$1"; shift
    local tmp code
    tmp="$(mktemp "$JANUS_TMP/http.XXXXXX")"
    code="$(http_fetch GET "$url" "$tmp" "$@")"
    rm -f "$tmp"
    printf '%s' "$code"
}

# Comprueba que el proxy/Tor funciona y muestra la IP de salida
net_check() {
    ui_section "Comprobación de red"
    local ip
    ip="$(JANUS_USE_CACHE=0 http_get "https://api.ipify.org")" \
        && ui_kv "IP de salida" "$ip" \
        || { ui_err "Sin conectividad HTTP (¿proxy/Tor caído?)"; return 1; }
    if (( JANUS_USE_TOR )); then
        local tor
        tor="$(JANUS_USE_CACHE=0 http_get "https://check.torproject.org/api/ip" | jq -r '.IsTor' 2>/dev/null)"
        ui_kv "Tor activo" "${tor:-desconocido}"
    fi
}

# -----------------------------------------------------------------------------
#  JSON
# -----------------------------------------------------------------------------
json_ok() { jq -e . >/dev/null 2>&1 <<<"$1"; }
# jget JSON FILTRO  -> valor crudo o vacío
jget() { jq -r "$2 // empty" 2>/dev/null <<<"$1"; }

# -----------------------------------------------------------------------------
#  HALLAZGOS (findings)
#  Cada hallazgo es una línea JSON en findings.jsonl del caso:
#  {"ts","case","module","target","target_type","type","value","data":{...}}
# -----------------------------------------------------------------------------
# emit TYPE VALUE [JSON_EXTRA]
emit() {
    local ftype="$1" value="$2" extra="${3:-}"
    [[ -z "$value" ]] && return 0
    json_ok "$extra" || extra='{}'
    local line
    line="$(jq -nc \
        --arg ts "$(now_iso)" --arg case "${JANUS_CASE:-}" \
        --arg module "${JANUS_MOD_NAME:-manual}" \
        --arg target "${JANUS_TARGET:-}" --arg ttype "${JANUS_TARGET_TYPE:-}" \
        --arg type "$ftype" --arg value "$value" --argjson data "$extra" \
        '{ts:$ts, case:$case, module:$module, target:$target, target_type:$ttype, type:$type, value:$value, data:$data}')"
    if [[ -n "${JANUS_CASE_DIR:-}" ]]; then
        (
            flock -w 10 9
            printf '%s\n' "$line" >>"$JANUS_CASE_DIR/findings.jsonl"
        ) 9>"$JANUS_CASE_DIR/.findings.lock"
    fi
    [[ -n "${JANUS_MOD_OUT:-}" ]] && printf '%s\n' "$line" >>"$JANUS_MOD_OUT/findings.jsonl"
    (( JANUS_JSON_OUT )) && printf '%s\n' "$line"
    ui_found_t "$ftype" "$value"
    return 0
}

# Guarda salida cruda del módulo: comando | save_raw nombre.txt
save_raw() {
    [[ -n "${JANUS_MOD_OUT:-}" ]] || { cat >/dev/null; return 0; }
    cat >"$JANUS_MOD_OUT/$1"
}

# -----------------------------------------------------------------------------
#  PUENTE PYTHON
# -----------------------------------------------------------------------------
py_bin() {
    if [[ -x "$JANUS_VENV/bin/python" ]]; then printf '%s' "$JANUS_VENV/bin/python"
    else command -v python3; fi
}

# py_run nombre_modulo [args...]  -> ejecuta py/janus_py/<nombre>.py
# py_run_t SEGUNDOS MÓDULO [args]: como py_run pero con límite de tiempo
# ("timeout" no puede ejecutar funciones de bash)
py_run_t() {
    local secs="$1" mod="$2"; shift 2
    PYTHONPATH="$JANUS_PY_DIR${PYTHONPATH:+:$PYTHONPATH}" \
    JANUS_ROOT="$JANUS_ROOT" JANUS_DATA_DIR="$JANUS_DATA_DIR" \
        timeout "$secs" "$(py_bin)" -m "janus_py.$mod" "$@"
}

py_run() {
    local mod="$1"; shift
    PYTHONPATH="$JANUS_PY_DIR${PYTHONPATH:+:$PYTHONPATH}" \
    JANUS_ROOT="$JANUS_ROOT" JANUS_DATA_DIR="$JANUS_DATA_DIR" \
        "$(py_bin)" -m "janus_py.$mod" "$@"
}

# -----------------------------------------------------------------------------
#  DNS
#  dns_query NOMBRE TIPO -> respuestas una por línea (formato "dig +short")
#  Modos (JANUS_DNS_MODE): auto | dig | doh
#    auto: si hay Tor o proxy usa DoH por el mismo túnel (evita fugas DNS),
#          si no, dig contra el resolver del sistema o JANUS_DNS_RESOLVER.
# -----------------------------------------------------------------------------
JANUS_DNS_MODE="${JANUS_DNS_MODE:-auto}"
JANUS_DNS_RESOLVER="${JANUS_DNS_RESOLVER:-}"
JANUS_DOH_URL="${JANUS_DOH_URL:-https://cloudflare-dns.com/dns-query}"

_dns_effective_mode() {
    case "$JANUS_DNS_MODE" in
        dig|doh) printf '%s' "$JANUS_DNS_MODE" ;;
        *) if (( JANUS_USE_TOR )) || [[ -n "$JANUS_PROXY" ]] || ! have dig; then printf doh; else printf dig; fi ;;
    esac
}

_dns_type_num() {
    case "${1^^}" in
        A) echo 1 ;; NS) echo 2 ;; CNAME) echo 5 ;; SOA) echo 6 ;; PTR) echo 12 ;; MX) echo 15 ;;
        TXT) echo 16 ;; AAAA) echo 28 ;; SRV) echo 33 ;; DS) echo 43 ;; DNSKEY) echo 48 ;;
        CAA) echo 257 ;; HTTPS) echo 65 ;; *) echo 0 ;;
    esac
}

# Respuesta DoH en JSON crudo (cacheada por el cliente HTTP)
_doh_raw() {
    http_get "$JANUS_DOH_URL?name=$1&type=${2^^}" -H 'accept: application/dns-json'
}

dns_query() {
    local name="$1" type="${2:-A}"
    if [[ "$(_dns_effective_mode)" == doh ]]; then
        local num; num="$(_dns_type_num "$type")"
        _doh_raw "$name" "$type" 2>/dev/null \
            | jq -r --argjson t "$num" '.Answer[]? | select(.type==$t) | .data' 2>/dev/null \
            | sed 's/\.$//'
    else
        local srv=(); [[ -n "$JANUS_DNS_RESOLVER" ]] && srv=("@$JANUS_DNS_RESOLVER")
        dig +short +time=3 +tries=2 "${srv[@]}" "$name" "$type" 2>/dev/null \
            | grep -v '^;;' | sed 's/\.$//'
    fi
}

# dns_status NOMBRE [TIPO] -> NOERROR | NXDOMAIN | SERVFAIL | REFUSED | TIMEOUT
dns_status() {
    local name="$1" type="${2:-A}" st
    if [[ "$(_dns_effective_mode)" == doh ]]; then
        st="$(_doh_raw "$name" "$type" 2>/dev/null | jq -r '.Status // empty' 2>/dev/null)"
        case "$st" in 0) echo NOERROR ;; 2) echo SERVFAIL ;; 3) echo NXDOMAIN ;; 5) echo REFUSED ;; *) echo TIMEOUT ;; esac
    else
        local srv=(); [[ -n "$JANUS_DNS_RESOLVER" ]] && srv=("@$JANUS_DNS_RESOLVER")
        st="$(dig +noall +comments +time=3 +tries=2 "${srv[@]}" "$name" "$type" 2>/dev/null \
              | sed -n 's/.*status: \([A-Z]*\).*/\1/p' | head -1)"
        printf '%s\n' "${st:-TIMEOUT}"
    fi
}

# Resuelve A+AAAA de un nombre. Imprime IPs separadas por espacio.
dns_resolve() {
    { dns_query "$1" A; dns_query "$1" AAAA; } | grep -E '^[0-9a-fA-F:.]+$' | sort -u | tr '\n' ' ' | sed 's/ $//'
}

# ¿Pertenece el nombre al dominio (o es el propio dominio)?
in_scope() { local n="${1,,}" d="${2,,}"; [[ "$n" == "$d" || "$n" == *".$d" ]]; }

# Limpia una lista de hostnames: minúsculas, sin "*.", sin punto final, válidos y en alcance
clean_hosts() {   # stdin -> stdout ; uso: ... | clean_hosts dominio
    local d="${1,,}"
    tr 'A-Z' 'a-z' | tr -d '\r' | sed -E 's/^\*\.//; s/\.$//; s/^[[:space:]]+|[[:space:]]+$//g' \
        | grep -E '^([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' \
        | awk -v d="$d" '$0==d || substr($0, length($0)-length(d)) == "."d' | sort -u
}

# -----------------------------------------------------------------------------
#  EMISIÓN MASIVA
#  emit_stream: lee JSON Lines {"type","value","data"} por stdin y los registra
#  de una vez (un solo jq y un solo bloqueo). Para listas grandes.
# -----------------------------------------------------------------------------
JANUS_MAX_SHOW="${JANUS_MAX_SHOW:-40}"

emit_stream() {
    local tmp; tmp="$(mktemp "$JANUS_TMP/emit.XXXXXX")"
    jq -c --arg ts "$(now_iso)" --arg case "${JANUS_CASE:-}" --arg module "${JANUS_MOD_NAME:-manual}" \
        --arg target "${JANUS_TARGET:-}" --arg ttype "${JANUS_TARGET_TYPE:-}" \
        'select(.value != null and .value != "")
         | {ts:$ts, case:$case, module:$module, target:$target, target_type:$ttype,
            type:.type, value:(.value|tostring), data:(.data // {})}' 2>/dev/null \
        | jq -sc 'reduce .[] as $x ({s:{}, o:[]}; ($x.type + "\u0000" + $x.value) as $k
                  | if .s[$k] then . else .s[$k] = true | .o += [$x] end) | .o[]' >"$tmp" 2>/dev/null
    local n; n="$(wc -l <"$tmp")"
    (( n == 0 )) && { rm -f "$tmp"; return 0; }
    if [[ -n "${JANUS_CASE_DIR:-}" ]]; then
        ( flock -w 30 9; cat "$tmp" >>"$JANUS_CASE_DIR/findings.jsonl" ) 9>"$JANUS_CASE_DIR/.findings.lock"
    fi
    [[ -n "${JANUS_MOD_OUT:-}" ]] && cat "$tmp" >>"$JANUS_MOD_OUT/findings.jsonl"
    (( JANUS_JSON_OUT )) && cat "$tmp"
    if (( ! JANUS_QUIET )); then
        jq -r '"\(.type)\t\(.value)"' "$tmp" | head -n "$JANUS_MAX_SHOW" | while IFS=$'\t' read -r t v; do
            ui_found_t "$t" "$v"
        done
        (( n > JANUS_MAX_SHOW )) && ui_found "${C_GRY}… y $(( n - JANUS_MAX_SHOW )) más (todo guardado en el caso)${C_RST}"
    fi
    rm -f "$tmp"
}

# Construye una línea para emit_stream: jl TIPO VALOR [JSON_DATA]
jl() { local d="${3:-}"; [[ -z "$d" ]] && d='{}'; jq -nc --arg t "$1" --arg v "$2" --argjson d "$d" '{type:$t, value:$v, data:$d}'; }

# URL-encode (para parámetros de APIs)
urlencode() { jq -rn --arg s "$1" '$s|@uri'; }

# Wordlist: busca primero en SecLists (Kali) y si no usa la incluida
wordlist() {   # wordlist nombre_incluido ruta_seclists...
    local bundled="$JANUS_SHARE/wordlists/$1"; shift
    local p
    for p in "$@"; do [[ -r "$p" ]] && { printf '%s' "$p"; return; }; done
    printf '%s' "$bundled"
}

# Identifica proveedores/tecnologías a partir de registros DNS (data/dns_signatures.tsv)
# dns_sig_match TIPO VALOR -> nombres de proveedor (uno por línea)
dns_sig_match() {
    local kind="$1" val="${2,,}" t re name
    while IFS=$'\t' read -r t re name; do
        [[ -z "$t" || "$t" == \#* || "$t" != "$kind" ]] && continue
        [[ "$val" =~ $re ]] && printf '%s\n' "$name"
    done <"$JANUS_SHARE/mx_providers.tsv"
}

# ¿Se puede usar esta herramienta externa de red? En modo pruebas (JANUS_MOCK_DIR) no:
# las pruebas deben ser herméticas y rápidas aunque el sistema tenga amass, sherlock, etc.
# (salvo los dobles de tests/mocks/bin, como el nmap falso).
net_tool() {
    local p; p="$(dep_bin "$1")"; [[ -n "$p" ]] || return 1
    [[ -z "${JANUS_MOCK_DIR:-}" || "$p" == "$JANUS_ROOT/tests/mocks/"* ]]
}
offline_test() { [[ -n "${JANUS_MOCK_DIR:-}" ]]; }
