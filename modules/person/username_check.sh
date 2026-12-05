#!/usr/bin/env bash
# @name      username_check
# @category  person
# @targets   username,email
# @desc      Busca un usuario en 55 APIs propias + WhatsMyName (600+ sitios) + sherlock y maigret, con verificación, datos de perfil y relación entre perfiles
# @deps      jq curl python3
# @mode      passive
# @timeout   2400
# @version   4.2
# =============================================================================
#  Fuentes (se combinan y se quitan duplicados en la ficha):
#    1. Lista propia (data/username_sites.tsv): APIs JSON = confianza alta.
#    2. WhatsMyName: 600+ sitios con firmas de "existe / no existe" mantenidas por
#       la comunidad OSINT. Se descarga y se refresca sola cada 7 días.
#    3. sherlock y maigret si están instalados (se lanzan a la vez que lo demás).
#  Verificación (ideas de Aliens Eye):
#    - Control: cada acierto se repite con un usuario que no puede existir; si la web
#      responde igual, el perfil baja a "quizás" (JANUS_CONTROL_CHECK=0 lo desactiva).
#    - Veredicto con puntuación 0-100: encontrado / quizás. Páginas antibots,
#      de error o que dan 404 nunca pasan de "quizás".
#    - Datos de cada perfil (nombre, bio, foto, enlaces) de OpenGraph, JSON-LD o la API.
#    - Relación: agrupa perfiles de la misma persona (misma foto, enlaces, nombre, bio).
#    - Usuarios enlazados (JANUS_RECURSE=1 · -R): busca también los usuarios distintos
#      que aparecen en las bios (1 salto, máx. JANUS_RECURSE_MAX, def. 3).
#  Profundidad (JANUS_USER_DEPTH): normal = maigret top 500 · exhaustiva = todos.
#  Para emails se usa la parte local como usuario (salvo cuentas de rol).
#  Nada se queda colgado: si en JANUS_STALL_SECS (90 s) no termina ninguna
#  comprobación más, las que queden se cortan y la búsqueda sigue.
# =============================================================================

# Usuario de control: no puede existir en ninguna web
CTL="${JANUS_CONTROL_USER:-zq$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom 2>/dev/null | head -c 12)x}"
STALL="${JANUS_STALL_SECS:-90}"

# -----------------------------------------------------------------------------
#  Progreso para la barra: la búsqueda se divide en fases con su tramo del 0-100 %
#  ($JANUS_MOD_OUT/.progress = "P <porcentaje> <detalle>")
# -----------------------------------------------------------------------------
_progress_pct() { printf 'P %s %s\n' "$1" "$2" >"$JANUS_MOD_OUT/.progress.tmp" 2>/dev/null && mv -f "$JANUS_MOD_OUT/.progress.tmp" "$JANUS_MOD_OUT/.progress"; }
# _phase_watch DESDE HASTA TOTAL "texto" PATRÓN...: cuenta lo terminado y estima el tiempo restante
_phase_watch() {
    local a="$1" b="$2" tot="$3" txt="$4"; shift 4
    local pats=("$@") n p t0=$SECONDS
    (( tot < 1 )) && tot=1
    while :; do
        n=0; for p in "${pats[@]}"; do n=$(( n + $(compgen -G "$p" | wc -l) )); done
        (( n > tot )) && n=$tot
        _progress_pct "$(( a + (b - a) * n / tot ))" "$txt $n/$tot · $(_eta "$n" "$tot" $(( SECONDS - t0 )))"
        sleep 0.4
    done
}
# _phase_wait DESDE HASTA "texto" SEG_ESPERADOS: fase sin contador (avanza con el tiempo)
_phase_wait() {
    local a="$1" b="$2" txt="$3" exp="${4:-120}" t0=$SECONDS e
    while :; do
        e=$(( SECONDS - t0 ))
        _progress_pct "$(( a + (b - a) * e / (e + exp) ))" "$txt"
        sleep 1
    done
}
# Contadores fuera de la lista de trabajos: así "wait" (pool_wait) no los espera
_bg() { "$@" & BG_PID=$!; disown "$BG_PID" 2>/dev/null; }
_bg_stop() { [[ -n "${1:-}" ]] && kill "$1" 2>/dev/null; return 0; }

# _site_probe método url firma fichero -> rc 0 si "existe"; código HTTP en PROBE_CODE
_site_probe() {
    local method="$1" url="$2" sig="$3" f="$4"
    case "$method" in
        status)  PROBE_CODE="$(http_fetch GET "$url" "$f" --max-redirs 0 2>/dev/null)"; [[ "$PROBE_CODE" == 200 ]] ;;
        json)    PROBE_CODE="$(http_fetch GET "$url" "$f" -H 'accept: application/json')"
                 [[ "$PROBE_CODE" == 200 && -n "$(jq -r "$sig // empty" "$f" 2>/dev/null)" ]] ;;
        absent)  PROBE_CODE="$(http_fetch GET "$url" "$f")"; [[ "$PROBE_CODE" == 200 ]] && ! grep -qiE "$sig" "$f" ;;
        present) PROBE_CODE="$(http_fetch GET "$url" "$f")"; [[ "$PROBE_CODE" == 200 ]] && grep -qiE "$sig" "$f" ;;
        *) PROBE_CODE=""; return 1 ;;
    esac
}

# Línea de acierto: red, url, puntuación, fuente, avisos, fichero con la respuesta, código
_hit() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; }

_check_site() {
    local name="$1" url="$2" method="$3" sig="$4" prof="$5" u="$6"
    local s; s="$(slugify "$name")"
    local f="$HIT_DIR/.body_b_$s" code score=75 flags=""
    if _site_probe "$method" "${url//\{\}/$u}" "${sig//\{\}/$u}" "$f"; then
        code="$PROBE_CODE"; [[ "$method" == json ]] && score=95
        if (( ${JANUS_CONTROL_CHECK:-1} )) && _site_probe "$method" "${url//\{\}/$CTL}" "${sig//\{\}/$CTL}" "$f.ctl"; then
            flags="control"
        fi
        _hit "$name" "${prof//\{\}/$u}" "$score" janus "$flags" "$f" "$code" >"$HIT_DIR/b_$s"
    else
        code="$PROBE_CODE"
        # Bloqueado por antibots/límite: se apunta para el segundo intento con curl_cffi
        [[ "$code" =~ ^(403|429|503)$ ]] && jq -nc --arg k "$method" --arg n "$name" \
            --arg url "${url//\{\}/$u}" --arg cu "${url//\{\}/$CTL}" --arg sig "${sig//\{\}/$u}" --arg cs "${sig//\{\}/$CTL}" \
            --arg pr "${prof//\{\}/$u}" --arg cf "$HIT_DIR/.code_b_$s" --arg sl "b_$s" \
            '{kind:$k, name:$n, method:"GET", url:$url, ctl_url:$cu, sig:$sig, ctl_sig:$cs, profile:$pr,
              source:"janus", code_file:$cf, slug:$sl}' >"$HIT_DIR/.retry_b_$s.json"
    fi
    printf '%s\n' "${code:-000}" >"$HIT_DIR/.code_b_$s"
}

# WhatsMyName: existe si el código es e_code, aparece e_string y no m_string
_wmn_probe() {   # usa ecode/estr/mstr/hdr_args del llamador
    local method="$1" url="$2" body="$3" f="$4" args=("${hdr_args[@]}")
    [[ "$method" == POST ]] && args+=(--data-raw "$body")
    PROBE_CODE="$(http_fetch "$method" "$url" "$f" "${args[@]}" 2>/dev/null)"
    [[ "$PROBE_CODE" == "$ecode" ]] || return 1
    [[ -n "$estr" ]] && ! grep -qF -- "$estr" "$f" && return 1
    [[ -n "$mstr" ]] && grep -qF -- "$mstr" "$f" && return 1
    return 0
}

_wmn_check() {
    local u="$2" name cat method url body hdr ecode estr mcode mstr pretty
    # Separador '|': con tabuladores, bash se come los campos vacíos
    IFS='|' read -r name cat method url body hdr ecode estr mcode mstr pretty <<<"$1"
    _d() { printf '%s' "$1" | base64 -d 2>/dev/null; }
    name="$(_d "$name")"; url="$(_d "$url")"; body="$(_d "$body")"; estr="$(_d "$estr")"; mstr="$(_d "$mstr")"; pretty="$(_d "$pretty")"
    local hdr_args=(--max-redirs 0) k v
    while IFS=$'\t' read -r k v; do [[ -n "$k" ]] && hdr_args+=(-H "$k: $v"); done < <(_d "$hdr" | jq -r 'to_entries[] | "\(.key)\t\(.value)"' 2>/dev/null)
    local s; s="$(slugify "$name")"
    local f="$HIT_DIR/.body_w_$s" flags="" code
    if _wmn_probe "$method" "$url" "$body" "$f"; then
        code="$PROBE_CODE"
        if (( ${JANUS_CONTROL_CHECK:-1} )) && _wmn_probe "$method" "${url//"$u"/$CTL}" "${body//"$u"/$CTL}" "$f.ctl"; then
            flags="control"
        fi
        _hit "$name" "$pretty" 75 whatsmyname "$flags" "$f" "$code" >"$HIT_DIR/w_$s"
    else
        code="$PROBE_CODE"
        if [[ "$code" =~ ^(403|429|503)$ && "$code" != "$ecode" ]]; then
            jq -nc --arg n "$name" --arg m "$method" --arg url "$url" --arg cu "${url//"$u"/$CTL}" \
                --arg b "$body" --arg cb "${body//"$u"/$CTL}" --argjson h "$(_d "$hdr" | jq -c 'if type=="object" then . else {} end' 2>/dev/null || echo '{}')" \
                --arg e "$ecode" --arg es "$estr" --arg ms "$mstr" --arg pr "$pretty" \
                --arg cf "$HIT_DIR/.code_w_$s" --arg sl "w_$s" \
                '{kind:"wmn", name:$n, method:$m, url:$url, ctl_url:$cu, body:$b, ctl_body:$cb, headers:$h,
                  e_code:$e, e_string:$es, m_string:$ms, profile:$pr, source:"whatsmyname", code_file:$cf, slug:$sl}' \
                >"$HIT_DIR/.retry_w_$s.json" 2>/dev/null
        fi
    fi
    printf '%s\n' "${code:-000}" >"$HIT_DIR/.code_w_$s"
}

# _plan_sites USUARIO: prepara la lista de comprobaciones (total exacto para la barra)
_plan_sites() {
    local u="$1"
    N_OWN_PLAN="$(awk -F'\t' -v u="$u" '!/^#/ && NF >= 3 && !(index($2, "{}.") && index(u, "."))' "$JANUS_SHARE/username_sites.tsv" | wc -l)"
    WMN_PLAN="$JANUS_TMP/wmn_plan_$(slugify "$u").txt"; : >"$WMN_PLAN"
    [[ -n "$WMN_FILE" ]] && py_run wmn plan "$WMN_FILE" "$u" >"$WMN_PLAN" 2>/dev/null
    PLAN_TOTAL=$(( N_OWN_PLAN + $(wc -l <"$WMN_PLAN") ))
}

# _search_sites USUARIO: lista propia + WhatsMyName en paralelo (aciertos en $HIT_DIR)
_search_sites() {
    local u="$1" name url method sig prof line
    N_OWN=0; N_WMN=0
    while IFS=$'\t' read -r name url method sig prof; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        [[ "$url" == *'{}.'* && "$u" == *.* ]] && continue
        (( N_OWN++ )); pool_run _check_site "$name" "$url" "$method" "$sig" "$prof" "$u"
    done <"$JANUS_SHARE/username_sites.tsv"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        (( N_WMN++ )); pool_run _wmn_check "$line" "$u"
    done <"$WMN_PLAN"
}

# Espera a las comprobaciones de sitios (no a sherlock/maigret ni a la barra);
# si en $STALL segundos no termina ninguna más, corta las que queden
_wait_sites() {
    local skip_re="^($(IFS='|'; echo "${EXT_PIDS[*]:-x}"))$" last=-1 tl=$SECONDS nd p
    while (( $(jobs -rp | grep -vcE "$skip_re") > 0 )); do
        nd="$(compgen -G "$HIT_DIR/.code_*" | wc -l)"
        if (( nd != last )); then last=$nd; tl=$SECONDS
        elif (( SECONDS - tl >= STALL )); then
            log_file "username_check: $(jobs -rp | grep -vcE "$skip_re") comprobaciones atascadas ${STALL}s: se cortan"
            for p in $(jobs -rp | grep -vE "$skip_re"); do _kill_tree "$p"; done
            sleep 1; for p in $(jobs -rp | grep -vE "$skip_re"); do _kill_tree "$p" KILL; done
            break
        fi
        sleep 0.3
    done
}

# _fetch_list FICHERO_URLS SALIDA_TSV PREFIJO: descarga cada URL (proxy/Tor/caché de Janus)
_fetch_one() {
    local url="$1" f="$2" code
    code="$(http_fetch GET "$url" "$f" --max-time 20 2>/dev/null)"
    printf '%s\t%s\t%s\n' "$url" "$f" "${code:-000}" >"$f.row"
}
_fetch_list() {
    local list="$1" out="$2" pre="$3" i=0 url
    : >"$out"
    [[ -s "$list" ]] || return 0
    while IFS= read -r url; do
        [[ -z "$url" ]] && continue
        (( i++ )); pool_run _fetch_one "$url" "$JANUS_TMP/${pre}_$i"
    done <"$list"
    pool_wait_stall "$STALL" "$JANUS_TMP/${pre}_*.row"
    cat "$JANUS_TMP/${pre}_"*.row >>"$out" 2>/dev/null || true
}

# curl_cffi disponible y activado (JANUS_CFFI=0 lo apaga)
_cffi_on() {
    (( ${JANUS_CFFI:-1} )) || return 1
    [[ -n "${CFFI_OK:-}" ]] || { py_run antibot status >/dev/null 2>&1 && CFFI_OK=1 || CFFI_OK=0; }
    (( CFFI_OK ))
}
# Segundo intento con la huella de Chrome en los sitios de $HIT_DIR que bloquearon (403/429/503)
_cffi_retry() {
    local n res
    n="$(compgen -G "$HIT_DIR/.retry_*.json" | wc -l)"
    (( n > 0 )) && _cffi_on || return 0
    _progress_pct "${1:-0}" "segundo intento antibots: $n sitios"
    res="$(py_run_t 240 antibot check "$HIT_DIR" 2>/dev/null | tail -1)"
    [[ -n "$res" ]] && log_file "username_check: curl_cffi $res"
    local fnd; fnd="$(jq -r '.found // 0' <<<"$res" 2>/dev/null)"; [[ "$fnd" =~ ^[0-9]+$ ]] || fnd=0
    CFFI_FOUND=$(( ${CFFI_FOUND:-0} + fnd ))
    CFFI_TRIED=$(( ${CFFI_TRIED:-0} + n ))
}

# _profiles HIT_DIR USUARIO [VÍA] -> perfiles analizados (JSONL) por stdout
_profiles() {
    local hd="$1" u="$2" via="${3:-}" tag; tag="$(slugify "$u")"
    py_run uprofile merge "$hd" >"$JANUS_TMP/merged_$tag.jsonl" 2>/dev/null
    # Aciertos sin página (sherlock/maigret): se abre el perfil para verificarlo y leer sus datos
    : >"$JANUS_TMP/bodies_$tag.tsv"
    if (( ${JANUS_PROFILE_META:-1} )); then
        jq -r 'select((.body // "") == "") | .url' "$JANUS_TMP/merged_$tag.jsonl" 2>/dev/null | head -80 >"$JANUS_TMP/tofetch_$tag.txt"
        _fetch_list "$JANUS_TMP/tofetch_$tag.txt" "$JANUS_TMP/bodies_$tag.tsv" "page_$tag"
    fi
    py_run uprofile enrich "$JANUS_TMP/merged_$tag.jsonl" "$JANUS_TMP/bodies_$tag.tsv" "$u" "$via" 2>/dev/null \
        >"$JANUS_TMP/enr_$tag.jsonl"
    # Páginas con antibots o bloqueadas: se reabren con la huella de Chrome y se vuelven a analizar
    if grep -qE '"(antibot|page_blocked)"' "$JANUS_TMP/enr_$tag.jsonl" 2>/dev/null && _cffi_on \
        && py_run_t 240 antibot repage "$JANUS_TMP/enr_$tag.jsonl" "$u" "$JANUS_TMP/cffi_$tag" \
            >"$JANUS_TMP/enr2_$tag.jsonl" 2>/dev/null && [[ -s "$JANUS_TMP/enr2_$tag.jsonl" ]]; then
        cat "$JANUS_TMP/enr2_$tag.jsonl"
    else
        cat "$JANUS_TMP/enr_$tag.jsonl"
    fi
}

run() {
    local u="$JANUS_TARGET"
    if [[ "$JANUS_TARGET_TYPE" == email ]]; then
        u="${JANUS_TARGET%@*}"
        [[ "${u,,}" =~ ^(admin|info|contact|contacto|sales|ventas|support|soporte|help|hr|rrhh|jobs|marketing|press|noreply|no-reply|postmaster|webmaster|abuse|security|office|hello|hola|team|it|billing)$ ]] \
            && skip "'$u' es una cuenta de rol, no un usuario personal"
    fi
    [[ "$u" =~ ^[A-Za-z0-9._-]{2,40}$ ]] || skip "usuario no válido para búsqueda: $u"
    ui_kv "Usuario" "$u"
    HIT_DIR="$JANUS_TMP/hits_root"; mkdir -p "$HIT_DIR"
    local depth="${JANUS_USER_DEPTH:-normal}" pw
    # Tramos de la barra: sitios · sherlock/maigret · perfiles · enlazados · fotos/relación
    local P_SITES=70 P_EXT=78 P_PAGES=88 P_LINK=95
    (( ${JANUS_RECURSE:-0} )) || { P_SITES=74; P_EXT=84; P_PAGES=95; P_LINK=95; }
    _progress_pct 0 "preparando"

    # --- sherlock y maigret en segundo plano (tardan más: empiezan primero)
    local bin; EXT_PIDS=()
    # Con --tor/--proxy NADA sale por la conexión directa:
    #   sherlock usa requests -> --proxy (socks5h resuelve el DNS también por Tor)
    #   maigret: su --tor-proxy solo sirve para webs .onion; para el resto hace falta --proxy
    #   (o torsocks, que además encapsula el DNS)
    local sh_px=() mg_wrap=() mg_px=()
    if (( JANUS_USE_TOR )); then
        sh_px=(--proxy "$JANUS_TOR_PROXY")
        if have torsocks; then mg_wrap=(torsocks); else mg_px=(--proxy "${JANUS_TOR_PROXY/socks5h:/socks5:}"); fi
    elif [[ -n "$JANUS_PROXY" ]]; then
        sh_px=(--proxy "$JANUS_PROXY"); mg_px=(--proxy "$JANUS_PROXY")
    fi
    if net_tool sherlock && bin="$(dep_bin sherlock)"; then
        ( timeout 600 "$bin" "$u" --print-found --no-color --timeout 15 "${sh_px[@]}" --folderoutput "$JANUS_MOD_OUT/sherlock" \
            >"$JANUS_MOD_OUT/sherlock.txt" 2>&1 ) &
        EXT_PIDS+=($!)
    fi
    if net_tool maigret && bin="$(dep_bin maigret)"; then
        local sites=(--top-sites 500); [[ "$depth" == exhaustiva ]] && sites=(-a)
        ( timeout 1000 "${mg_wrap[@]}" "$bin" "$u" "${sites[@]}" --no-color --no-progressbar --timeout 15 "${mg_px[@]}" \
            -J simple --folderoutput "$JANUS_MOD_OUT/maigret" >"$JANUS_MOD_OUT/maigret.txt" 2>&1 ) &
        EXT_PIDS+=($!)
    fi

    # --- Lista propia + WhatsMyName (con prueba de control en cada acierto)
    local threads=$(( JANUS_THREADS < 25 ? 25 : JANUS_THREADS ))
    WMN_FILE="$(wmn_dataset)" || WMN_FILE=""
    [[ -n "$WMN_FILE" ]] || ui_warn "WhatsMyName no disponible (sin conexión a GitHub): solo la lista propia"
    _plan_sites "$u"
    _bg _phase_watch 0 "$P_SITES" "$PLAN_TOTAL" "sitios" "$HIT_DIR/.code_*"; pw=$BG_PID
    pool_init "$(( threads + ${#EXT_PIDS[@]} ))"
    _search_sites "$u"
    local n_own=$N_OWN n_wmn=$N_WMN
    _wait_sites
    _bg_stop "$pw"
    _cffi_retry "$P_SITES"

    # --- Esperar a sherlock y maigret (tienen su propio límite de tiempo)
    local still=0 p; for p in "${EXT_PIDS[@]}"; do kill -0 "$p" 2>/dev/null && still=1; done
    if (( still )); then
        local who=(); [[ -n "$(dep_bin maigret 2>/dev/null)" ]] && who+=(maigret); [[ -n "$(dep_bin sherlock 2>/dev/null)" ]] && who+=(sherlock)
        local expect=120; [[ "$depth" == exhaustiva ]] && expect=600
        _bg _phase_wait "$P_SITES" "$P_EXT" "esperando a $(IFS=/; echo "${who[*]:-sherlock/maigret}")" "$expect"; pw=$BG_PID
        wait "${EXT_PIDS[@]}" 2>/dev/null
        _bg_stop "$pw"
    fi
    pool_wait

    # --- Resultados de sherlock y maigret
    if [[ -s "$JANUS_MOD_OUT/sherlock.txt" ]]; then
        grep -aE '^\[\+\] ' "$JANUS_MOD_OUT/sherlock.txt" | sed -E 's/^\[\+\] ([^:]+): (https?:[^ ]+).*$/\1\t\2\t65\tsherlock\t\t\t/' \
            | awk -F'\t' 'NF >= 3 && $2 ~ /^http/' >"$HIT_DIR/x_sherlock" 2>/dev/null || true
    fi
    local mj; mj="$(ls "$JANUS_MOD_OUT"/maigret/*simple*.json 2>/dev/null | head -1)"
    if [[ -s "$mj" ]]; then
        # Informe JSON de maigret: perfiles confirmados + datos extraídos de cada perfil
        jq -r 'to_entries[] | select((.value.status.status // "") == "Claimed")
               | "\(.key)\t\(.value.url_user // .value.status.url)\t70\tmaigret\t\t\t"' "$mj" 2>/dev/null >"$HIT_DIR/x_maigret"
        jq -c --arg u "$u" 'to_entries[] | select((.value.status.status // "") == "Claimed") | .key as $site
               | (.value.status.ids // {}) | to_entries[]
               | select(.key | test("^(fullname|name|first_name|last_name|location|country|city|bio|about|website|links|email|gender|birthday|created_at|image)$"))
               | {type:(if (.key|test("location|country|city")) then "location" elif (.key|test("fullname|^name$")) then "person"
                        elif .key=="email" then "email" else "note" end),
                  value:(if (.key|test("location|country|city|fullname|^name$|email")) then (.value|tostring)
                         else ($site + " · " + .key + ": " + (.value|tostring|.[0:160])) end),
                  data:{source:("maigret · " + $site), field:.key, tag:"profile_data", username:$u}}' "$mj" 2>/dev/null \
            >"$JANUS_TMP/maigret_ids.jsonl"
    elif [[ -s "$JANUS_MOD_OUT/maigret.txt" ]]; then
        grep -aE '^\[\+\] ' "$JANUS_MOD_OUT/maigret.txt" | sed -E 's/^\[\+\] ([^:]+): (https?:[^ ]+).*$/\1\t\2\t70\tmaigret\t\t\t/' \
            | awk -F'\t' 'NF >= 3 && $2 ~ /^http/' >"$HIT_DIR/x_maigret" 2>/dev/null || true
    fi

    # --- Unión sin duplicados + veredicto + datos de cada perfil (se abren los de sherlock/maigret)
    pool_init "$threads"
    local all="$JANUS_TMP/profiles_all.jsonl" ntf
    ntf="$(py_run uprofile merge "$HIT_DIR" 2>/dev/null | jq -r 'select((.body // "") == "") | .url' 2>/dev/null | head -80 | wc -l)"
    _bg _phase_watch "$P_EXT" "$P_PAGES" "$ntf" "verificando perfiles" "$JANUS_TMP/page_$(slugify "$u")_*.row"; pw=$BG_PID
    _profiles "$HIT_DIR" "$u" >"$all"
    _bg_stop "$pw"

    # --- Usuarios enlazados desde las bios (1 salto)
    local n_linked=0 lu via v links=()
    if (( ${JANUS_RECURSE:-0} )); then
        while IFS= read -r v; do links+=("$v"); done < <(py_run uprofile linked "$all" "$u" "${JANUS_RECURSE_MAX:-3}" 2>/dev/null)
        local nl=${#links[@]} a b
        for v in "${links[@]}"; do
            IFS=$'\t' read -r lu via <<<"$v"
            [[ "$lu" =~ ^[A-Za-z0-9._-]{2,40}$ ]] || continue
            a=$(( P_PAGES + (P_LINK - P_PAGES) * n_linked / nl )); b=$(( P_PAGES + (P_LINK - P_PAGES) * (n_linked + 1) / nl ))
            (( n_linked++ ))
            ui_kv "Siguiendo" "$lu  (enlazado desde: $via)"
            jq -nc --arg v "$lu" --arg via "$via" --arg u "$u" \
                '{type:"username", value:$v, data:{source:("bio de " + $via), tag:"linked_username", from:$u}}' | emit_stream
            HIT_DIR="$JANUS_TMP/hits_l$n_linked"; mkdir -p "$HIT_DIR"
            _plan_sites "$lu"
            _bg _phase_watch "$a" "$b" "$PLAN_TOTAL" "enlazado $lu ($n_linked/$nl):" "$HIT_DIR/.code_*"; pw=$BG_PID
            EXT_PIDS=(); _search_sites "$lu"; _wait_sites; pool_wait
            _bg_stop "$pw"; _cffi_retry "$b"
            _profiles "$HIT_DIR" "$lu" "$via" >>"$all"
        done
    fi

    # --- Relación entre perfiles (fotos, enlaces, nombre, bio)
    local final="$all"
    if (( ${JANUS_CORRELATE:-1} )) && [[ -s "$all" ]]; then
        py_run uprofile avatars "$all" 2>/dev/null | head -60 >"$JANUS_TMP/avatars.txt"
        _bg _phase_watch "$P_LINK" 99 "$(wc -l <"$JANUS_TMP/avatars.txt")" "fotos de perfil" "$JANUS_TMP/avatar_*.row"; pw=$BG_PID
        _fetch_list "$JANUS_TMP/avatars.txt" "$JANUS_TMP/avatars.tsv" "avatar"
        _bg_stop "$pw"; _progress_pct 99 "relacionando perfiles"
        final="$JANUS_TMP/profiles_final.jsonl"
        py_run uprofile correlate "$all" "$JANUS_TMP/avatars.tsv" "$JANUS_MOD_OUT/groups.json" >"$final" 2>/dev/null || final="$all"
    fi
    cp -f "$final" "$JANUS_MOD_OUT/profiles.jsonl" 2>/dev/null

    local blocked nf nm ng total
    total="$(cat "$JANUS_TMP"/hits_root/.code_* 2>/dev/null | wc -l)"
    blocked="$(cat "$JANUS_TMP"/hits_root/.code_* 2>/dev/null | grep -cE '^(403|429|000|5[0-9][0-9])$')"
    # Si muchos sitios no respondieron, "no aparece" no es fiable: se avisa en la ficha
    (( total > blocked )) && checked Perfiles
    (( blocked > 0 )) && unverified Perfiles "$blocked de $total sitios no respondieron o bloquearon"
    grep -qi "socks" "$JANUS_MOD_OUT/sherlock.txt" 2>/dev/null && grep -qiE "missing dependenc|InvalidSchema" "$JANUS_MOD_OUT/sherlock.txt" \
        && unverified sherlock "le falta soporte SOCKS para Tor/proxy (pip install pysocks)"
    nf="$(jq -s '[.[] | select(.verdict=="found" and (.via // "") == "")] | length' "$final" 2>/dev/null)"
    nm="$(jq -s '[.[] | select(.verdict=="maybe" and (.via // "") == "")] | length' "$final" 2>/dev/null)"
    ng="$(jq 'length' "$JANUS_MOD_OUT/groups.json" 2>/dev/null)"
    ui_kv "Sitios comprobados" "$n_own propios + $n_wmn WhatsMyName$( [[ -f "$JANUS_TMP/hits_root/x_sherlock" ]] && echo " + sherlock")$( [[ -f "$JANUS_TMP/hits_root/x_maigret" ]] && echo " + maigret")"
    ui_kv "Bloqueados/errores" "${blocked:-0}"
    (( ${CFFI_TRIED:-0} )) && ui_kv "Segundo intento (curl_cffi)" "$CFFI_TRIED sitios · ${CFFI_FOUND:-0} perfiles recuperados"
    ui_kv "Encontrado en" "${nf:-0} (+ ${nm:-0} quizás)"
    (( n_linked )) && ui_kv "Usuarios enlazados" "$n_linked"
    ui_kv "Misma persona" "${ng:-0} grupo(s)"

    # --- Hallazgos
    jq -c '{type:"social_profile", value:.url,
            data:{network, username, score, verdict, flags,
                  confidence:(if .score >= 85 then "high" elif .score >= 60 then "medium" else "low" end),
                  source:(.sources[0] // .source), sources, display_name:.name, bio, avatar, links,
                  via:(.via // null), group:(.group // null)}}' "$final" 2>/dev/null | emit_stream
    # Nombres visibles de los perfiles encontrados del usuario buscado
    # (solo si es fiable: perfil con >= 85 % o el mismo nombre en 2+ perfiles)
    jq -sc --arg u "$u" '[.[] | select(.verdict=="found" and (.via // "") == "" and (.name // "") != ""
            and ((.name|ascii_downcase|gsub("[^a-z0-9]";"")) != ($u|ascii_downcase|gsub("[^a-z0-9]";""))))]
           | group_by(.name|ascii_downcase) | .[] | select(length >= 2 or any(.[]; .score >= 85))
           | {type:"person", value:.[0].name, data:{source:("perfil " + ([.[].network] | join(", "))), tag:"display_name"}}' \
        "$final" 2>/dev/null | emit_stream
    if [[ -s "$JANUS_MOD_OUT/groups.json" ]]; then
        jq -c '.[] | {type:"note", value:("Grupo " + (.id|tostring) + ": " + ([.members[].network] | join(", "))),
                      data:{tag:"profile_group", group:.id, members, reasons}}' "$JANUS_MOD_OUT/groups.json" 2>/dev/null | emit_stream
    fi
    [[ -s "$JANUS_TMP/maigret_ids.jsonl" ]] && emit_stream <"$JANUS_TMP/maigret_ids.jsonl"
    _progress_pct 100 "listo"
    return 0
}
