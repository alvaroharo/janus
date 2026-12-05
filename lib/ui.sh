#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/ui.sh
#  Colores, banner, mensajes, tablas, prompts y spinner.
#  Todo lo "humano" va a stderr; stdout queda libre para datos (--json).
# =============================================================================
[[ -n "${_JANUS_UI_LOADED:-}" ]] && return 0
_JANUS_UI_LOADED=1
shopt -s extglob

# --- Paleta. Truecolor si el terminal lo soporta, si no 256 colores, si no los 8 básicos.
JANUS_COLOR_DEPTH=0     # 0 sin color · 8 · 256 · 24
_ui_depth() {
    case "${COLORTERM:-}" in truecolor|24bit) echo 24; return ;; esac
    local n; n="$(tput colors 2>/dev/null || echo 8)"
    [[ "${TERM:-}" == *256color* ]] && n=256
    (( n >= 256 )) && echo 256 || echo 8
}
# _fg R G B [básico] -> secuencia de color de texto
_fg() {
    case "$JANUS_COLOR_DEPTH" in
        24)  printf '\e[38;2;%d;%d;%dm' "$1" "$2" "$3" ;;
        256) printf '\e[38;5;%dm' $(( 16 + 36*($1*5/255) + 6*($2*5/255) + ($3*5/255) )) ;;
        8)   printf '\e[%sm' "${4:-37}" ;;
    esac
}
_bg() {
    case "$JANUS_COLOR_DEPTH" in
        24)  printf '\e[48;2;%d;%d;%dm' "$1" "$2" "$3" ;;
        256) printf '\e[48;5;%dm' $(( 16 + 36*($1*5/255) + 6*($2*5/255) + ($3*5/255) )) ;;
        8)   printf '\e[%sm' "${4:-47}" ;;
    esac
}

ui_setup_colors() {
    local use=0
    case "$JANUS_COLOR" in
        always) use=1 ;;
        never)  use=0 ;;
        *)      [[ -t 2 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]] && use=1 ;;
    esac
    if (( use )); then
        JANUS_COLOR_DEPTH="$(_ui_depth)"
        C_RST=$'\e[0m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[2m'; C_UL=$'\e[4m'; C_IT=$'\e[3m'
        # Las dos caras de Jano: cian (pasado) y violeta (futuro)
        C_CYN="$(_fg 0 215 255 36)";   C_BLU="$(_fg 95 135 255 34)";  C_VIO="$(_fg 175 95 255 35)"
        C_MAG="$(_fg 255 95 215 35)";  C_GRN="$(_fg 95 215 135 32)";  C_YEL="$(_fg 255 200 60 33)"
        C_RED="$(_fg 255 85 95 31)";   C_ORG="$(_fg 255 150 70 33)";  C_WHT="$(_fg 240 240 245 97)"
        C_GRY="$(_fg 120 125 145 90)"; C_TEA="$(_fg 60 200 190 36)";  C_PNK="$(_fg 255 120 160 35)"
        # Fondos para "badges"
        B_CYN="$(_bg 0 175 215 46)";  B_VIO="$(_bg 135 75 215 45)";  B_GRN="$(_bg 40 160 90 42)"
        B_RED="$(_bg 200 50 60 41)";  B_YEL="$(_bg 230 170 30 43)";  B_GRY="$(_bg 70 75 95 100)"
        B_MAG="$(_bg 190 60 160 45)"; K_INK="$(_fg 15 15 25 30)"
    else
        JANUS_COLOR_DEPTH=0
        C_RST=""; C_BOLD=""; C_DIM=""; C_UL=""; C_IT=""
        C_RED=""; C_GRN=""; C_YEL=""; C_BLU=""; C_MAG=""; C_CYN=""; C_WHT=""; C_GRY=""
        C_VIO=""; C_ORG=""; C_TEA=""; C_PNK=""
        B_CYN=""; B_VIO=""; B_GRN=""; B_RED=""; B_YEL=""; B_GRY=""; B_MAG=""; K_INK=""
    fi
}

# Etiqueta con fondo: ui_badge "$B_GRN" "PASIVO"
ui_badge() { if [[ -n "$C_RST" ]]; then printf '%s%s%s %s %s' "$1" "$K_INK" "$C_BOLD" "$2" "$C_RST"; else printf '[%s]' "$2"; fi; }

# Texto con degradado horizontal cian -> violeta -> magenta (solo truecolor/256)
_ui_gradient_line() {
    local line="$1" n=${#1} i r g b t
    # Solo con 256 colores o truecolor y locale UTF-8 (para no partir caracteres multibyte)
    if (( JANUS_COLOR_DEPTH != 24 && JANUS_COLOR_DEPTH != 256 )) || [[ "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" != *[Uu][Tt][Ff]* ]]; then
        printf '%s%s%s\n' "$C_CYN$C_BOLD" "$line" "$C_RST"; return
    fi
    for (( i = 0; i < n; i++ )); do
        t=$(( i * 1000 / (n > 1 ? n - 1 : 1) ))
        if (( t < 500 )); then r=$(( 0 + 175 * t / 500 )); g=$(( 215 - 120 * t / 500 )); b=255
        else r=$(( 175 + 80 * (t - 500) / 500 )); g=$(( 95 )); b=$(( 255 - 40 * (t - 500) / 500 )); fi
        printf '%s%s' "$(_fg "$r" "$g" "$b")" "${line:i:1}"
    done
    printf '%s\n' "$C_RST"
}

# Logo de JANUS con el degradado (versión de una línea en ventanas estrechas)
ui_logo() {
    local l
    if (( ${UI_COLS:-80} < 52 )); then
        printf '   ' >&2; _ui_gradient_line "▌ J A N U S ▐" >&2
        return 0
    fi
    while IFS= read -r l; do printf '   ' >&2; _ui_gradient_line "$l" >&2; done <<'EOF'
     ██╗ █████╗ ███╗   ██╗██╗   ██╗███████╗
     ██║██╔══██╗████╗  ██║██║   ██║██╔════╝
     ██║███████║██╔██╗ ██║██║   ██║███████╗
██   ██║██╔══██║██║╚██╗██║██║   ██║╚════██║
╚█████╔╝██║  ██║██║ ╚████║╚██████╔╝███████║
 ╚════╝ ╚═╝  ╚═╝╚═╝  ╚═══╝ ╚═════╝ ╚══════╝
EOF
}

# ui_title_line "TEXTO": título + versión
ui_title_line() {
    printf '   %s◐%s %s%s%s %s◑%s   %s\n' "$C_CYN" "$C_RST" "$C_WHT$C_BOLD" "$1" "$C_RST" "$C_VIO" "$C_RST" \
        "$(ui_badge "$B_GRY" "v$JANUS_VERSION")" >&2
}

ui_banner() {
    (( JANUS_QUIET )) && return 0
    ui_refresh_width
    printf '\n' >&2
    ui_logo
    if (( UI_COLS < 52 )); then ui_title_line "OSINT de personas"
    else ui_title_line "Investigación OSINT de personas"; fi
    printf '\n' >&2
}

# --- Mensajes
_ui_msg() { (( JANUS_QUIET )) && [[ "$1" != "err" ]] && return 0
    local kind="$1"; shift
    case "$kind" in
        info)  printf '  %s●%s %s\n' "$C_BLU" "$C_RST" "$*" >&2 ;;
        ok)    printf '  %s✔%s %s\n' "$C_GRN$C_BOLD" "$C_RST" "$*" >&2 ;;
        warn)  printf '  %s▲%s %s%s%s\n' "$C_YEL$C_BOLD" "$C_RST" "$C_YEL" "$*" "$C_RST" >&2 ;;
        err)   printf '  %s✖%s %s%s%s\n' "$C_RED$C_BOLD" "$C_RST" "$C_RED" "$*" "$C_RST" >&2 ;;
        debug) printf '  %s· %s%s\n' "$C_GRY" "$*" "$C_RST" >&2 ;;
    esac
}
ui_info()  { _ui_msg info  "$@"; }
ui_ok()    { _ui_msg ok    "$@"; }
ui_warn()  { _ui_msg warn  "$@"; }
ui_err()   { _ui_msg err   "$@"; }
ui_debug() { (( JANUS_VERBOSE )) && _ui_msg debug "$@"; return 0; }

# Color por tipo de hallazgo
_ui_type_color() {
    case "$1" in
        domain|subdomain|ns|mx) printf '%s' "$C_BLU" ;;
        ip|netblock|asn|port|service) printf '%s' "$C_ORG" ;;
        email|phone) printf '%s' "$C_GRN" ;;
        username|social_profile|person) printf '%s' "$C_VIO" ;;
        organization|location) printf '%s' "$C_PNK" ;;
        technology|cert|dns_record|txt) printf '%s' "$C_TEA" ;;
        vuln|credential_leak|breach) printf '%s' "$C_RED$C_BOLD" ;;
        *) printf '%s' "$C_GRY" ;;
    esac
}
# ui_found "texto" (compatibilidad) · ui_found_t TIPO VALOR
ui_found() { (( JANUS_QUIET )) && return 0; printf '  %s│%s %s\n' "$C_GRY" "$C_RST" "$*" >&2; }
ui_found_t() {
    (( JANUS_QUIET )) && return 0
    local t="$1" v="$2" col mark="├" ; col="$(_ui_type_color "$t")"
    [[ "$t" =~ ^(vuln|credential_leak|breach)$ ]] && mark="▲"
    printf '  %s%s%s %s%-15s%s %s\n' "$col" "$mark" "$C_RST" "$col" "$t" "$C_RST" "$v" >&2
}

# -----------------------------------------------------------------------------
#  ANCHO DE LA TERMINAL: todo se dibuja al ancho real (máx. 74, mín. 36)
# -----------------------------------------------------------------------------
ui_cols() {
    local c="" sz
    if sz="$({ stty size </dev/tty; } 2>/dev/null)"; then c="${sz#* }"; fi
    [[ "$c" =~ ^[0-9]+$ && "$c" -gt 0 ]] || c="$(tput cols 2>/dev/null || true)"
    [[ "$c" =~ ^[0-9]+$ && "$c" -gt 0 ]] || c="${COLUMNS:-80}"
    printf '%s' "$c"
}
ui_refresh_width() {
    UI_COLS="$(ui_cols)"
    UI_BOX_W=$(( UI_COLS - 6 ))
    (( UI_BOX_W > 74 )) && UI_BOX_W=74
    (( UI_BOX_W < 36 )) && UI_BOX_W=36
    export UI_COLS UI_BOX_W
}

# Resultado clave:valor alineado
# Ancho visible de un texto (ignora colores ANSI y cuenta UTF-8 como 1 columna)
ui_vwidth() {
    local LC_ALL=C s="$1"
    s="${s//$'\e['*([0-9;])m/}"
    s="${s//[$'\x80'-$'\xbf']/}"
    printf '%s' "${#s}"
}

# ui_trunc "texto" N: recorta a N columnas visibles con "…" sin partir colores ni caracteres
ui_trunc() {
    local s="$1" max="$2"
    (( $(ui_vwidth "$s") <= max )) && { printf '%s' "$s"; return; }
    local LC_ALL=C out="" i=0 n=${#1} vis=0 c j
    while (( i < n )); do
        c="${s:i:1}"
        if [[ "$c" == $'\e' ]]; then
            j=$i; while (( j < n )) && [[ "${s:j:1}" != m ]]; do (( j++ )); done
            out+="${s:i:j-i+1}"; i=$(( j + 1 )); continue
        fi
        if [[ "$c" == [$'\x80'-$'\xbf'] ]]; then out+="$c"; (( i++ )); continue; fi
        (( vis >= max - 1 )) && break
        out+="$c"; (( vis++ )); (( i++ ))
    done
    printf '%s…%s' "$out" "$C_RST"
}

ui_kv() {
    (( JANUS_QUIET )) && return 0
    local pad=$(( 18 - $(ui_vwidth "$1") )); (( pad < 1 )) && pad=1
    printf '  %s%s%*s%s %s\n' "$C_GRY" "$1" "$pad" '' "$C_RST" "$2" >&2
}

ui_section() {
    (( JANUS_QUIET )) && return 0
    ui_refresh_width
    local title="$1" width=$(( ${UI_BOX_W:-74} - 2 )) line n
    title="$(ui_trunc "$title" $(( width - 6 )))"
    n=$(( width - $(ui_vwidth "$title") - 4 )); (( n < 1 )) && n=1
    printf -v line '%*s' "$n" ''
    printf '\n  %s◆%s %s%s%s %s%s%s\n' "$C_CYN" "$C_RST" "$C_BOLD$C_WHT" "$title" "$C_RST" "$C_VIO$C_DIM" "${line// /─}" "$C_RST" >&2
}

ui_hr() { (( JANUS_QUIET )) && return 0; local l; printf -v l '%*s' "${UI_BOX_W:-74}" ''; printf '  %s%s%s\n' "$C_GRY$C_DIM" "${l// /─}" "$C_RST" >&2; }

# -----------------------------------------------------------------------------
#  CAJAS PARA MENÚS
#  ui_box_open "TÍTULO" · ui_box_line "texto" · ui_box_sep · ui_box_close
# -----------------------------------------------------------------------------
UI_BOX_W="${UI_BOX_W:-74}"
ui_box_open() {
    ui_refresh_width
    local t w=$UI_BOX_W tw l r line
    t=" $(ui_trunc "$1" $(( UI_BOX_W - 6 ))) "
    tw="$(ui_vwidth "$t")"; l=$(( (w - tw) / 2 )); r=$(( w - tw - l ))
    printf -v line '%*s' "$l" ''; printf '  %s╭%s%s' "$C_VIO" "${line// /─}" "$C_RST" >&2
    printf '%s%s%s' "$C_BOLD$C_WHT" "$t" "$C_RST" >&2
    printf -v line '%*s' "$r" ''; printf '%s%s╮%s\n' "$C_CYN" "${line// /─}" "$C_RST" >&2
}
ui_box_line() {
    local txt="${1:-}" pad
    # Nada puede empujar el borde derecho: si no cabe, se recorta con "…"
    (( $(ui_vwidth "$txt") > UI_BOX_W - 2 )) && txt="$(ui_trunc "$txt" $(( UI_BOX_W - 2 )))"
    pad=$(( UI_BOX_W - 1 - $(ui_vwidth "$txt") )); (( pad < 0 )) && pad=0
    printf '  %s│%s %s%*s%s│%s\n' "$C_VIO" "$C_RST" "$txt" "$pad" '' "$C_CYN" "$C_RST" >&2
}
ui_box_sep() { local line; printf -v line '%*s' "$UI_BOX_W" ''; printf '  %s├%s┤%s\n' "$C_GRY" "${line// /┄}" "$C_RST" >&2; }
ui_box_close() { local line; printf -v line '%*s' "$UI_BOX_W" ''; printf '  %s╰%s╯%s\n' "$C_VIO" "${line// /─}" "$C_RST" >&2; }
# Opción de menú: ui_box_opt TECLA "Texto" ["descripción"]
ui_box_opt() {
    local k="$1" t="$2" d="${3:-}" key
    key="$(printf '%s%s %s %s' "$B_VIO$K_INK" "$C_BOLD" "$k" "$C_RST")"; [[ -z "$C_RST" ]] && key="[$k]"
    (( UI_BOX_W < 60 )) && d=""          # ventana estrecha: sin descripción
    if [[ -n "$d" ]]; then
        local pad=$(( 26 - $(ui_vwidth "$t") )); (( pad < 1 )) && pad=1
        ui_box_line " $key  $t$(printf '%*s' "$pad" '')$C_GRY$d$C_RST"
    else ui_box_line " $key  $t"; fi
}
ui_box_group() { ui_box_line "$C_CYN$C_BOLD$1$C_RST"; }

# Tabla simple: ui_table "COL1|COL2|COL3" "a|b|c" "d|e|f" ...
ui_table() {
    (( JANUS_QUIET )) && return 0
    local header="$1"; shift
    # Formateador propio en awk: calcula anchos ignorando secuencias de color
    # (column -t cuenta los códigos ANSI y desalinea las tablas coloreadas)
    {
        printf '%s\n' "$header"
        (( $# )) && printf '%s\n' "$@"
    } | LC_ALL=C awk -F'|' -v hs="$C_BOLD$C_UL" -v rs="$C_RST" '
        function vlen(s) { gsub(/\033\[[0-9;]*[A-Za-z]/, "", s); gsub(/[\200-\277]/, "", s); return length(s) }
        { rows[NR] = $0; n = split($0, f, "|"); if (n > maxc) maxc = n
          for (i = 1; i <= n; i++) if (vlen(f[i]) > w[i]) w[i] = vlen(f[i]) }
        END {
          for (r = 1; r <= NR; r++) {
            n = split(rows[r], f, "|"); line = ""
            for (i = 1; i <= n; i++) {
              pad = (i < n) ? w[i] - vlen(f[i]) + 2 : 0
              line = line f[i] sprintf("%*s", pad, "")
            }
            if (r == 1) printf "  %s%s%s\n", hs, line, rs; else printf "  %s\n", line
          }
        }' >&2
}

# --- Prompts (leen de /dev/tty para funcionar aunque stdin esté redirigido)
ui_ask() {   # ui_ask "Pregunta" [defecto] -> imprime respuesta en stdout
    local q="$1" def="${2:-}" ans
    if [[ -n "$def" ]]; then
        printf '  %s❯%s %s %s(%s)%s ' "$C_VIO$C_BOLD" "$C_RST" "$q" "$C_GRY" "$def" "$C_RST" >&2
    else
        printf '  %s❯%s %s ' "$C_VIO$C_BOLD" "$C_RST" "$q" >&2
    fi
    # -e: edición de línea (flechas, historial) y autocompletado de rutas con TAB.
    # readline dibuja lo que escribes en su salida: se manda a la terminal, no al
    # $(...) que recoge la respuesta, para que se vea al escribir.
    if { : >/dev/tty; } 2>/dev/null; then
        # En los menús: si cambia el ancho de la ventana se devuelve __R__ y el menú se redibuja.
        # readline se come SIGWINCH, así que un vigilante mira el ancho y corta la lectura con
        # SIGINT (marcado con un fichero para distinguirlo de un Ctrl+C de verdad).
        local wp="" flag="" st
        # Estado de la terminal: readline la pone sin eco mientras lee; si la lectura se corta
        # hay que devolverla tal cual o dejarías de ver lo que escribes
        st="$({ stty -g </dev/tty; } 2>/dev/null)"
        # (solo con carpeta temporal propia: nunca ficheros con nombre fijo en /tmp)
        if [[ -n "${UI_ASK_RESIZE:-}" && -n "${JANUS_TMP:-}" && -d "${JANUS_TMP:-}" ]]; then
            local me=$BASHPID w0; w0="$(ui_cols)"; flag="$JANUS_TMP/.resize.$me"; rm -f "$flag"
            exec 3>&1
            trap '[[ -n "'"$st"'" ]] && { stty "'"$st"'" </dev/tty; } 2>/dev/null
                  [[ -f "'"$flag"'" ]] && { rm -f "'"$flag"'"; printf "__R__" >&3; exit 0; }; exit 130' INT
            ( while sleep 0.4; do
                  kill -0 "$me" 2>/dev/null || exit 0
                  [[ "$(ui_cols)" != "$w0" ]] && { : >"$flag"; kill -INT "$me" 2>/dev/null; exit 0; }
              done ) & wp=$!; disown "$wp" 2>/dev/null
        fi
        IFS= read -e -r ans </dev/tty >/dev/tty 2>/dev/tty || ans=""
        [[ -n "$wp" ]] && kill "$wp" 2>/dev/null
        [[ -n "$st" ]] && { stty "$st" </dev/tty; } 2>/dev/null
    else
        IFS= read -r ans || ans=""
    fi
    printf '%s' "${ans:-$def}"
}

# -----------------------------------------------------------------------------
#  BARRA DE PROGRESO (fina, con el degradado del banner)
#  ui_bar_render PORCENTAJE ANCHO -> "━━━━━━────" coloreado
#  ui_bar_line "spinner" PORCENTAJE "detalle" -> línea completa ajustada al ancho
# -----------------------------------------------------------------------------
ui_bar_render() {
    local pct="$1" w="$2" fill i t r g b out=""
    fill=$(( pct * w / 100 )); (( fill > w )) && fill=$w
    for (( i = 0; i < w; i++ )); do
        if (( i < fill )); then
            if (( JANUS_COLOR_DEPTH == 24 || JANUS_COLOR_DEPTH == 256 )); then
                t=$(( i * 1000 / (w > 1 ? w - 1 : 1) ))
                if (( t < 500 )); then r=$(( 175 * t / 500 )); g=$(( 215 - 120 * t / 500 )); b=255
                else r=$(( 175 + 80 * (t - 500) / 500 )); g=95; b=$(( 255 - 40 * (t - 500) / 500 )); fi
                out+="$(_fg "$r" "$g" "$b")━"
            else out+="${C_CYN}━"; fi
        else
            (( i == fill )) && out+="$C_RST$C_GRY$C_DIM"
            out+="─"
        fi
    done
    printf '%s%s' "$out" "$C_RST"
}
# La terminal parte en varias filas una línea que ya no cabe (al estrechar la ventana).
# Se recuerda cuánto ocupaba la última barra ($JANUS_TMP/.bar_len) para borrarla entera.
ui_bar_clear() {
    # Sin terminal (salida a fichero o tubería) no hay barra que borrar: nada de códigos [K
    [[ -t 2 ]] || return 0
    local f="${JANUS_TMP:-}/.bar_len" len cols rows
    [[ -n "${JANUS_TMP:-}" ]] || f=/dev/null
    len="$(cat "$f" 2>/dev/null || echo 0)"
    [[ "$len" =~ ^[0-9]+$ ]] || len=0
    if (( len > 0 )); then
        cols="${1:-$(ui_cols)}"; (( cols < 1 )) && cols=80
        rows=$(( (len + cols - 1) / cols ))
        if (( rows > 1 )); then printf '\r\e[%dA\e[J' $(( rows - 1 )) >&2; else printf '\r\e[K' >&2; fi
    else
        printf '\r\e[K' >&2
    fi
    printf '0' >"$f" 2>/dev/null
}
ui_bar_line() {
    local spin="$1" pct="$2" detail="$3" cols w room
    cols="$(ui_cols)"
    w=$(( cols / 4 )); (( w > 30 )) && w=30; (( w < 8 )) && w=8
    room=$(( cols - w - 14 ))
    detail="$(ui_trunc "$detail" $(( room > 4 ? room : 4 )))"
    (( room < 6 )) && detail=""
    # Sin parpadeo: la línea se compone entera y se escribe de una vez encima de la anterior
    # (\r … \e[J borra solo lo que sobre), sin dejar nunca un fotograma vacío
    local line pre="" f="${JANUS_TMP:-}/.bar_len" len rows
    printf -v line '  %s%s%s %s %s%3d%%%s  %s%s%s' "$C_VIO$C_BOLD" "${spin:- }" "$C_RST" "$(ui_bar_render "$pct" "$w")" \
        "$C_WHT$C_BOLD" "$pct" "$C_RST" "$C_GRY" "$detail" "$C_RST"
    if [[ -t 2 && -n "${JANUS_TMP:-}" ]]; then
        len="$(cat "$f" 2>/dev/null || echo 0)"; [[ "$len" =~ ^[0-9]+$ ]] || len=0
        rows=$(( len > 0 ? (len + cols - 1) / cols : 1 ))
        (( rows > 1 )) && pre=$'\r'"$(printf '\e[%dA' $(( rows - 1 )))"   # la terminal la había partido
    fi
    printf '%s\r%s\e[J' "$pre" "$line" >&2
    [[ -n "${JANUS_TMP:-}" ]] && printf '%s' $(( 2 + 1 + 1 + w + 1 + 4 + 2 + $(ui_vwidth "$detail") )) >"$f" 2>/dev/null
}

# Fotograma N de la animación. Lista, no subcadena: cortar una cadena de caracteres
# multibyte depende del locale y, en modo C, sale un carácter roto (un cuadrado)
UI_SPIN_FRAMES=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
ui_spin_frame() { printf '%s' "${UI_SPIN_FRAMES[$(( $1 % ${#UI_SPIN_FRAMES[@]} ))]}"; }

# Cursor oculto mientras se dibuja la barra (si no, el bloque del cursor parpadea a su izquierda)
ui_cursor_hide() { [[ -t 2 ]] && printf '\e[?25l' >&2; return 0; }
ui_cursor_show() { [[ -t 2 ]] && printf '\e[?25h' >&2; return 0; }

ui_ask_secret() {
    local q="$1" ans
    printf '  %s❯%s %s %s(oculto)%s ' "$C_VIO$C_BOLD" "$C_RST" "$q" "$C_GRY" "$C_RST" >&2
    local st; st="$({ stty -g </dev/tty; } 2>/dev/null)"
    IFS= read -rs ans </dev/tty || ans=""
    [[ -n "$st" ]] && { stty "$st" </dev/tty; } 2>/dev/null
    printf '\n' >&2
    printf '%s' "$ans"
}

ui_confirm() {   # ui_confirm "¿Seguro?" [s|n]
    local q="$1" def="${2:-n}" ans hint="s/N"
    [[ "$def" == "s" ]] && hint="S/n"
    printf '  %s❯%s %s %s[%s]%s ' "$C_VIO$C_BOLD" "$C_RST" "$q" "$C_GRY" "$hint" "$C_RST" >&2
    IFS= read -r ans </dev/tty || ans=""
    ans="${ans:-$def}"
    [[ "${ans,,}" =~ ^(s|si|sí|y|yes)$ ]]
}

ui_pause() { printf '\n  %s↵  Pulsa Enter para continuar%s' "$C_GRY" "$C_RST" >&2; read -r _ </dev/tty || true; }

# --- Spinner para tareas largas: ui_spin "mensaje" cmd args...
ui_spin() {
    local msg="$1"; shift
    if (( JANUS_QUIET )) || [[ ! -t 2 ]]; then "$@"; return $?; fi
    "$@" &
    local pid=$! i=0
    while kill -0 "$pid" 2>/dev/null; do
        printf '\r%s%s%s %s' "$C_CYN" "$(ui_spin_frame $(( i++ )))" "$C_RST" "$msg" >&2
        sleep 0.1
    done
    wait "$pid"; local rc=$?
    printf '\r\e[K' >&2
    return $rc
}

# Barra de progreso: ui_progress actual total "texto"
ui_progress() {
    (( JANUS_QUIET )) && return 0
    [[ -t 2 ]] || return 0
    local cur="$1" tot="$2" txt="${3:-}" pct
    (( tot < 1 )) && tot=1
    pct=$(( cur * 100 / tot ))
    ui_bar_line "" "$pct" "$txt"
    (( cur >= tot )) && printf '\n' >&2
    return 0
}
