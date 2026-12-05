#!/usr/bin/env bash
# =============================================================================
#   Janus - Open Source Intelligence Framework
#   Punto de entrada: CLI + menú interactivo.
#   Uso: janus [opciones globales] <comando> [argumentos]   ·   janus help
# =============================================================================
set -o pipefail

# --- Localiza la instalación aunque se llame a través de un symlink
JANUS_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
export JANUS_ROOT

# --- Opciones fijadas por entorno tienen prioridad sobre janus.conf
for _v in JANUS_THREADS JANUS_TIMEOUT JANUS_RETRIES JANUS_RATE_DELAY JANUS_CACHE_TTL \
          JANUS_USE_CACHE JANUS_PROXY JANUS_USE_TOR JANUS_TOR_PROXY JANUS_UA_MODE \
          JANUS_UA_FIXED JANUS_COLOR JANUS_LOG_LEVEL JANUS_DNS_MODE JANUS_DNS_RESOLVER \
          JANUS_DOH_URL JANUS_MAX_SHOW JANUS_CRAWL_MAX JANUS_SUB_WORDLIST JANUS_MOD_PARALLEL \
          JANUS_MOD_TIMEOUT_DEFAULT JANUS_SUB_RESOLVE JANUS_OPEN_REPORTS JANUS_PHONE_REGION JANUS_USER_DEPTH \
          JANUS_RECURSE JANUS_RECURSE_MAX JANUS_CONTROL_CHECK JANUS_PROFILE_META JANUS_CORRELATE JANUS_CFFI JANUS_LOG_DAYS; do
    [[ -n "${!_v+x}" ]] && printf -v "_CLI_SET_$_v" 1
done
unset _v

# shellcheck source=lib/core.sh
for _l in core ui log platform config utils deps jobs case modules history password menu; do
    source "$JANUS_ROOT/lib/$_l.sh" || { echo "No se pudo cargar lib/$_l.sh" >&2; exit 1; }
done
ui_refresh_width 2>/dev/null || true
# Al salir (normal, Ctrl+C o error) la terminal vuelve a como estaba: siempre ves lo que escribes
JANUS_TTY_STATE="$({ stty -g </dev/tty; } 2>/dev/null || true)"
_janus_restore_tty() { [[ -n "${JANUS_TTY_STATE:-}" ]] && { stty "$JANUS_TTY_STATE" </dev/tty; } 2>/dev/null; return 0; }
# (core_cleanup la llama al salir)
unset _l

# Marca una opción como fijada por CLI
_cli() { printf -v "$1" '%s' "$2"; printf -v "_CLI_SET_$1" 1; }

# janus clave [--stdin]: la contraseña nunca va como argumento (quedaría en el historial de la shell)
cmd_password() {
    local stdin=0 a
    for a in "$@"; do
        case "$a" in
            --stdin) stdin=1 ;;
            *) ui_err "Por seguridad no escribas la contraseña en el comando: quedaría en el historial de tu shell."
               ui_info "Ejecuta solo ${C_BOLD}janus clave${C_RST} y escríbela cuando te la pida (no se verá)."
               ui_info "Si ya lo has hecho, bórrala del historial (zsh: edita ~/.zsh_history · bash: history -d)."
               return 2 ;;
        esac
    done
    password_interactive "$stdin"
}

usage() {
    # Colores de la herramienta: secciones como la ficha (◆), comandos en cian, opciones en violeta
    local H="$C_BOLD" c="$C_CYN" o="$C_VIO$C_BOLD" g="$C_GRY" r="$C_RST"
    # Relleno por ancho visible (printf cuenta bytes: "Teléfono" o "…" descuadrarían)
    _pad() { printf '%s%*s' "$1" $(( $2 - $(ui_vwidth "$1") > 0 ? $2 - $(ui_vwidth "$1") : 1 )) ''; }
    # En una terminal, cada línea se recorta a su ancho (nunca se parte)
    local cols=999; [[ -t 2 ]] && cols=$(( $(ui_cols) - 1 ))
    _ln()  { printf '%s\n' "$(ui_trunc "$1" "$cols")"; }
    _sec() { printf '\n  %s◆ %s%s\n' "$1$C_BOLD" "$2" "$r"; }
    _cmd() { _ln "    $c$(_pad "$1" 20)$r $2"; }
    _opt() { _ln "    $o$(_pad "$1" 20)$r $2"; }
    _obj() { _ln "    $C_TEA$(_pad "$1" 10)$r $2  $g${3:-}$r"; }
    {
        printf '\n'; ui_refresh_width; ui_logo
        ui_title_line "Investigación OSINT de personas desde la terminal"

        _sec "$C_CYN" "USO"
        _cmd "janus"              "menú interactivo"
        _cmd "janus <objetivo>"   "busca y muestra la ficha (teléfono, email o usuario)"
        _cmd "janus buscar <obj…>" "igual, para varios objetivos o con opciones"

        _sec "$C_TEA" "OBJETIVOS"     # cada sección: título y elementos del mismo color
        _obj "Teléfono" "+34 6XX XXX XXX · 6XXXXXXXX" "(sin prefijo usa JANUS_PHONE_REGION, def. ES)"
        _obj "Email"    "nombre@dominio.com"
        _obj "Usuario"  "johndoe" "(--tipo username fuerza el tipo)"

        _sec "$C_BLU" "COMANDOS"; c="$C_BLU"
        _cmd "buscar <obj…>"   "-m módulos · -i fichero (uno por línea) · --tipo phone|email|username"
        _cmd "historial"       "búsquedas anteriores"
        _cmd "ver <nº>"        "vuelve a mostrar la ficha de una búsqueda del historial"
        _cmd "dorks <nº>"      "enlaces de Google/Bing preparados para esa búsqueda"
        _cmd "clave"           "¿está filtrada tu contraseña? (oculta; nunca sale del equipo)"
        _cmd "modulos"         "módulos disponibles y su estado"
        _cmd "config …"        "keys · set-key NOMBRE · unset-key NOMBRE · keys-info · show · set"
        _cmd "deps …"          "check · install · python · jq · wmn (actualizar WhatsMyName)"
        _cmd "doctor"          "diagnóstico (plataforma, dependencias, API keys, red)"
        _cmd "version · help"  ""

        c="$C_CYN"
        _sec "$C_VIO" "OPCIONES"
        _opt "-A, --activo"     "incluye comprobaciones activas (holehe, verificación SMTP)"
        _opt "    --tor"        "todo por Tor (también holehe, sherlock y maigret)"
        _opt "    --proxy URL"  "todo por un proxy HTTP/SOCKS"
        _opt "-X, --exhaustivo" "usuarios: maigret en todos sus sitios (3000+, más lento)"
        _opt "-R, --enlazados"  "usuarios: busca también los usuarios enlazados en las bios"
        _opt "-v, --verbose"    "muestra la salida completa de cada módulo"
        _opt "-j, --json"       "resultados en JSON Lines por stdout"
        _opt "-q, --quiet"      "sin salida en pantalla"
        _opt "    --no-color"   "sin colores"

        _sec "$C_GRY" "EJEMPLOS"
        printf '    %s$%s janus %s+447700900123%s\n' "$g" "$r" "$C_WHT" "$r"
        printf '    %s$%s janus %sjohndoe%s\n' "$g" "$r" "$C_WHT" "$r"
        printf '    %s$%s janus %s-A%s nombre@example.com\n' "$g" "$r" "$o" "$r"
        printf '    %s$%s janus %s--tor%s buscar %s-i%s lista.txt\n\n' "$g" "$r" "$o" "$r" "$o" "$r"
    } >&2
}

# -----------------------------------------------------------------------------
#  PARSEO DE OPCIONES GLOBALES (pueden ir en cualquier posición)
# -----------------------------------------------------------------------------
ARGS=()
parse_globals() {
    while (( $# )); do
        case "$1" in
            -C|--case)      _cli JANUS_CASE "${2:?--case necesita un nombre}"; shift ;;
            -A|--active|--activo) JANUS_ACTIVE=1 ;;
            -X|--exhaustivo) _cli JANUS_USER_DEPTH exhaustiva ;;
            -R|--recursivo|--enlazados) _cli JANUS_RECURSE 1 ;;
            -t|--threads)   _cli JANUS_THREADS "${2:?}"; shift ;;
            -P|--parallel)  _cli JANUS_MOD_PARALLEL "${2:?}"; shift ;;
            -T|--timeout)   _cli JANUS_TIMEOUT "${2:?}"; shift ;;
            --rate)         _cli JANUS_RATE_DELAY "${2:?}"; shift ;;
            --proxy)        _cli JANUS_PROXY "${2:?}"; shift ;;
            --tor)          _cli JANUS_USE_TOR 1 ;;
            --no-cache)     _cli JANUS_USE_CACHE 0 ;;
            -j|--json)      JANUS_JSON_OUT=1; JANUS_QUIET=1 ;;
            -v|--verbose)   JANUS_VERBOSE=1 ;;
            -q|--quiet)     JANUS_QUIET=1 ;;
            --no-color)     _cli JANUS_COLOR never ;;
            -h|--help)      ARGS+=(help) ;;
            --)             shift; ARGS+=("$@"); break ;;
            *)              ARGS+=("$1") ;;
        esac
        shift
    done
}

# Valida números de las opciones
validate_opts() {
    local v
    for v in JANUS_THREADS JANUS_MOD_PARALLEL JANUS_TIMEOUT JANUS_RETRIES JANUS_CACHE_TTL; do
        [[ "${!v}" =~ ^[0-9]+$ ]] || die "$v debe ser un número entero (valor: ${!v})"
    done
    [[ "$JANUS_RATE_DELAY" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "JANUS_RATE_DELAY debe ser numérico"
    (( JANUS_MOD_PARALLEL > 32 )) && JANUS_MOD_PARALLEL=32
    (( JANUS_THREADS > 200 )) && JANUS_THREADS=200
    return 0
}

# -----------------------------------------------------------------------------
#  COMANDOS
# -----------------------------------------------------------------------------
cmd_scan() {
    local mods="" cat="" input="" targets=()
    while (( $# )); do
        case "$1" in
            -m|--modules)  mods="${2:?}"; shift ;;
            -c|--category) cat="${2:?}"; shift ;;
            -i|--input)    input="${2:?}"; shift ;;
            --type|--tipo) JANUS_FORCE_TYPE="${2:?}"; export JANUS_FORCE_TYPE; shift ;;
            -*)            die "Opción de scan desconocida: $1" ;;
            *)             targets+=("$1") ;;
        esac
        shift
    done
    if [[ -n "$input" ]]; then
        [[ -r "$input" ]] || die "No puedo leer $input"
        local l
        while IFS= read -r l || [[ -n "$l" ]]; do
            l="${l%$'\r'}"; l="${l#"${l%%[![:space:]]*}"}"; l="${l%"${l##*[![:space:]]}"}"
            [[ -z "$l" || "$l" == \#* ]] && continue
            targets+=("$l")
        done <"$input"
    fi
    (( ${#targets[@]} )) || die "Indica al menos un objetivo: janus <teléfono|email|usuario>"
    deps_check --quiet || log_warn "Faltan dependencias obligatorias (janus deps check)"
    (( JANUS_QUIET || JANUS_JSON_OUT )) || ui_banner
    local t rc=0 i=0
    for t in "${targets[@]}"; do
        (( i++ ))
        (( ${#targets[@]} > 1 )) && log_info "Objetivo $i/${#targets[@]}: $t"
        modules_run_scan "$t" "$mods" "$cat" || rc=1
    done
    return $rc
}

cmd_detect() {
    local t="${1:?Uso: janus detect <objetivo>}" type norm m res rows=()
    type="$(detect_target_type "$t")"
    norm="$(normalize_target "$t" "$type")"
    ui_section "Detección"
    ui_kv "Entrada" "$t"
    ui_kv "Tipo" "$type"
    ui_kv "Normalizado" "$norm"
    case "$type" in
        email) ui_kv "Dominio" "$(domain_from_email "$norm")"; ui_kv "Usuario" "${norm%@*}" ;;
        url)   ui_kv "Host" "$(domain_from_url "$norm")" ;;
        domain) ui_kv "Dominio registrable" "$(registrable_domain "$norm")" ;;
        ip)    is_private_ip "$norm" && ui_kv "Ámbito" "privada" || ui_kv "Ámbito" "pública" ;;
        hash)  ui_kv "Algoritmo probable" "$(hash_type "$norm")" ;;
    esac
    for m in "${MOD_ORDER[@]}"; do
        res="$(module_resolve_target "$m" "$type" "$norm")" || continue
        rows+=("$m|${MOD_MODE[$m]}|${res%%$'\t'*}|$(module_check "$m" >/dev/null && echo listo || module_check "$m")")
    done
    if (( ${#rows[@]} )); then
        ui_section "Módulos aplicables"
        ui_table "MÓDULO|MODO|COMO|ESTADO" "${rows[@]}"
    fi
    (( JANUS_JSON_OUT )) && jq -nc --arg i "$t" --arg ty "$type" --arg n "$norm" '{input:$i,type:$ty,normalized:$n}'
    return 0
}

cmd_modules() {
    local sub="${1:-list}"; shift || true
    case "$sub" in
        list|ls)
            local c="" ty=""
            while (( $# )); do case "$1" in --cat|-c) c="$2"; shift ;; --type) ty="$2"; shift ;; esac; shift; done
            modules_list "$c" "$ty" ;;
        info)  module_info "${1:?Uso: janus modules info <módulo>}" ;;
        *)     die "Subcomando desconocido: modules $sub" ;;
    esac
}

cmd_case() {
    local sub="${1:-list}"; shift || true
    case "$sub" in
        new)     case_new "${1:?Uso: janus case new <nombre> [descripción]}" "${*:2}" ;;
        list|ls) case_list ;;
        use)     case_use "${1:?Uso: janus case use <nombre>}" && log_ok "Caso activo: $1" ;;
        info)    case_info "${1:-}" ;;
        delete|rm) case_delete "${1:?Uso: janus case delete <nombre>}" ;;
        export)  case_export "${1:-$JANUS_CASE}" "${2:-$PWD}" ;;
        search)
            local pat="${1:?Uso: janus case search <patrón> [--type T]}" ty=""; shift
            [[ "${1:-}" == "--type" ]] && ty="${2:-}"
            [[ -n "$JANUS_CASE_DIR" ]] || die "No hay caso activo"
            case_search "$pat" "$ty" ;;
        *)       die "Subcomando desconocido: case $sub" ;;
    esac
}

cmd_config() {
    local sub="${1:-show}"; shift || true
    case "$sub" in
        show)       config_show ;;
        set)        config_set_option "${1:?Uso: janus config set <opción> <valor>}" "${2-}" ;;
        set-key)
            local name="${1:?Uso: janus config set-key <NOMBRE> [valor]}" val="${2:-}"
            # Sin valor: se pide oculto (no queda en el historial de la shell)
            [[ -z "$val" ]] && val="$(ui_ask_secret "Valor para $name")"
            [[ -n "$val" ]] || die "Valor vacío"
            config_set_key "$name" "$val" ;;
        unset-key)  config_unset_key "${1:?Uso: janus config unset-key <NOMBRE>}" ;;
        keys)       config_list_keys ;;
        keys-info)  config_keys_info ;;
        edit)       "${EDITOR:-nano}" "$JANUS_CONF_FILE" ;;
        edit-keys)  "${EDITOR:-nano}" "$JANUS_KEYS_FILE"; chmod 600 "$JANUS_KEYS_FILE" ;;
        path)       printf '%s\n%s\n' "$JANUS_CONF_FILE" "$JANUS_KEYS_FILE" ;;
        *)          die "Subcomando desconocido: config $sub" ;;
    esac
}

cmd_deps() {
    local sub="${1:-check}"; shift || true
    case "$sub" in
        check)   deps_check; deps_power ;;
        install) deps_install "$@" ;;
        python)  deps_python_setup ;;
        wmn)     wmn_dataset --force >/dev/null && log_ok "WhatsMyName actualizado: $(py_run wmn info "$(wmn_file)")" || log_error "No se pudo descargar WhatsMyName" ;;
        jq)      { [[ "${1:-}" == --if-missing ]] && [[ "$(_jq_try jq 2>/dev/null)" == ok ]]; } && return 0; deps_jq_static ;;
        *)       die "Subcomando desconocido: deps $sub" ;;
    esac
}

# -----------------------------------------------------------------------------
#  MAIN
# -----------------------------------------------------------------------------
main() {
    parse_globals "$@"
    # Permite opciones del subcomando antes del comando: "janus -m x scan dom" == "janus scan -m x dom"
    if [[ "${ARGS[0]:-}" == -* ]]; then
        local i
        for i in "${!ARGS[@]}"; do
            if [[ "${ARGS[i]}" =~ ^(buscar|scan|s|historial|history|ver|show|dorks|clave|password|pwned|modulos|modules|config|cfg|deps|net|platform|menu|doctor|version|help|detect|case)$ ]]; then
                ARGS=("${ARGS[i]}" "${ARGS[@]:0:i}" "${ARGS[@]:i+1}"); break
            fi
        done
    fi
    set -- "${ARGS[@]}"
    ui_setup_colors

    core_init_dirs || exit 1
    core_setup_traps
    log_init
    core_housekeeping
    platform_detect
    # jq es imprescindible: se valida antes de nada (salvo para instalar dependencias)
    if [[ ! "${ARGS[0]:-}" =~ ^(deps|version|help|-V|--version)$ ]]; then
        jq_selftest || { ui_info "Más ayuda: janus deps check  ·  janus doctor"; exit 1; }
    else
        jq_selftest >/dev/null 2>&1 || true
    fi
    config_load
    ui_setup_colors          # por si janus.conf cambió JANUS_COLOR
    validate_opts
    case_load_current
    modules_scan
    platform_warnings
    # Tor pedido pero no disponible: aviso claro con el comando correcto
    if (( JANUS_USE_TOR )) && ! platform_tor_running; then
        log_warn "Tor no está escuchando en ${JANUS_TOR_PROXY#*://}. Arráncalo con: $(platform_tor_start_hint)"
    fi

    # Los módulos escriben en un fichero (no en la terminal): heredan el uso de color
    [[ -n "$C_RST" ]] && JANUS_PARENT_COLOR=1 || JANUS_PARENT_COLOR=0
    # Todo el contexto JANUS_* pasa a los procesos de los módulos
    export "${!JANUS_@}"

    local cmd="${1:-}"; shift || true
    if [[ -z "$cmd" ]]; then
        if [[ -t 0 && -t 2 ]]; then cmd="menu"; else usage; exit 1; fi
    fi
    # Nunca se registra nada de lo que acompañe a "clave"
    # Nunca se registra lo que acompañe a "clave" ni a "config" (contraseñas, API keys)
    if [[ "$cmd" =~ ^(clave|password|pwned|contraseña)$ ]]; then log_file "Comando: $cmd"
    elif [[ "$cmd" == config ]]; then log_file "Comando: config ${1:-}"     # solo la suborden
    else log_file "Comando: $(_redact "$cmd $*")"; fi

    case "$cmd" in
        buscar|scan|s)  cmd_scan "$@" ;;
        historial|history|h) history_list "$@" ;;
        ver|show)       history_show "$@" ;;
        dorks)          history_dorks "$@" ;;
        clave|password|pwned|contraseña) cmd_password "$@" ;;
        modulos|modules|m) cmd_modules "$@" ;;
        detect|d)       cmd_detect "$@" ;;
        case)           cmd_case "$@" ;;
        config|cfg)     cmd_config "$@" ;;
        deps)           cmd_deps "$@" ;;
        net)            platform_info; net_check ;;
        platform)       platform_info ;;
        menu)           menu_main ;;
        doctor)         platform_info; deps_check; deps_power; config_list_keys; net_check ;;
        version|-V|--version) printf '%s %s\n' "$JANUS_NAME" "$JANUS_VERSION" ;;
        help|-h|--help|ayuda) usage ;;
        *)
            # Atajo: "janus <objetivo>" busca directamente
            if [[ "$(detect_target_type "$cmd")" != unknown ]]; then cmd_scan "$cmd" "$@"
            else ui_err "No reconozco «$(ui_trunc "$cmd" 40)» como comando ni como teléfono, email o usuario"; usage; exit 1; fi ;;
    esac
}

main "$@"
