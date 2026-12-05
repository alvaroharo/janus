#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/menu.sh
#  Menú interactivo: investigar un teléfono, email o usuario y ver la ficha.
# =============================================================================
[[ -n "${_JANUS_MENU_LOADED:-}" ]] && return 0
_JANUS_MENU_LOADED=1

_menu_header() {
    clear 2>/dev/null || printf '\n'
    ui_banner
}

_menu_read() { UI_ASK_RESIZE=1 ui_ask "${1:-Elige una opción}"; }
_menu_bad() { ui_warn "Opción no válida"; sleep 0.6; }

# =============================================================================
#  MENÚ PRINCIPAL
# =============================================================================
menu_main() {
    local op
    while true; do
        _menu_header
        ui_box_open "MENÚ PRINCIPAL"
        ui_box_group "◆ INVESTIGAR"
        ui_box_opt 1 "Teléfono" "+34 600 123 456"
        ui_box_opt 2 "Email" "nombre@dominio.com"
        ui_box_opt 3 "Nombre de usuario" "johndoe"
        ui_box_opt 4 "Autodetectar" "escribe cualquiera de los tres"
        ui_box_opt 5 "Lista desde un fichero" "uno por línea"
        ui_box_sep
        ui_box_group "◆ TU SEGURIDAD"
        ui_box_opt 6 "Comprobar contraseña" "¿está filtrada? nunca sale del equipo"
        ui_box_sep
        ui_box_group "◆ RESULTADOS"
        ui_box_opt 7 "Historial" "volver a ver búsquedas anteriores"
        ui_box_sep
        ui_box_group "◆ CONFIGURACIÓN"
        ui_box_opt 8 "Ajustes" "API keys, Tor, proxy, región…"
        ui_box_opt 9 "Diagnóstico" "dependencias y red"
        ui_box_sep
        ui_box_opt 0 "Salir"
        ui_box_close
        printf '\n' >&2
        op="$(_menu_read)"
        case "${op,,}" in
            1) _menu_search phone ;;
            2) _menu_search email ;;
            3) _menu_search username ;;
            4) _menu_search auto ;;
            5) _menu_search_file ;;
            6|c) _menu_password ;;
            7) _menu_history ;;
            8) _menu_settings ;;
            9) _menu_diag ;;
            0|q|salir|exit) printf '\n' >&2; ui_ok "Hasta luego."; return 0 ;;
            ""|__R__) ;;
            *) _menu_bad ;;
        esac
    done
}

_menu_password() {
    while true; do
        _menu_header
        password_interactive 0
        printf '\n' >&2
        ui_confirm "¿Comprobar otra contraseña?" n || return 0
    done
}

# =============================================================================
#  BÚSQUEDA
# =============================================================================
_menu_search() {
    local want="$1" label example target type
    case "$want" in
        phone)    label="Teléfono"; example="+34 600 123 456 · sin prefijo = ${JANUS_PHONE_REGION:-ES}" ;;
        email)    label="Email"; example="nombre@dominio.com" ;;
        username) label="Nombre de usuario"; example="johndoe" ;;
        auto)     label="Teléfono, email o usuario"; example="lo que tengas" ;;
    esac
    _search_box() {
        _menu_header
        ui_box_open "BUSCAR · ${label^^}"
        ui_box_line " ${C_GRY}Ejemplo:${C_RST} $example"
        ui_box_line " ${C_GRY}Enter vacío para volver${C_RST}"
        ui_box_close
        printf '\n' >&2
    }
    _search_box
    while true; do
        target="$(UI_ASK_RESIZE=1 ui_ask "$label")"
        [[ "$target" == __R__ ]] && { _search_box; continue; }    # ventana redimensionada
        [[ -z "$target" ]] && return
        type="$(detect_target_type "$target")"
        [[ "$want" == auto ]] && { [[ "$type" == unknown ]] && { ui_err "No parece un teléfono, email ni usuario"; continue; }; break; }
        if [[ "$type" != "$want" ]]; then
            # Un usuario puede tener solo números, etc.: se respeta lo que eligió el usuario
            if [[ "$want" == username && "$target" =~ ^[A-Za-z0-9._-]{2,40}$ ]]; then type=username; break; fi
            ui_warn "Eso no parece un ${label,,} válido."; continue
        fi
        break
    done

    # Comprobaciones activas: solo tienen sentido para email (holehe y SMTP)
    local active_before="$JANUS_ACTIVE"
    if [[ "$type" == email ]] && (( ! JANUS_ACTIVE )); then
        printf '\n' >&2
        ui_info "Las comprobaciones activas (holehe y verificación SMTP) dicen en qué servicios"
        ui_info "está registrado el email y si el buzón existe, pero interactúan con terceros."
        ui_confirm "¿Incluirlas en esta búsqueda?" n && JANUS_ACTIVE=1
    fi
    export JANUS_ACTIVE
    case_ensure >/dev/null 2>&1
    JANUS_FORCE_TYPE="$type" modules_run_scan "$target" "" ""
    JANUS_ACTIVE="$active_before"; export JANUS_ACTIVE
    _menu_after
}

_menu_after() {
    local op
    while true; do
        printf '\n' >&2
        ui_box_open "¿Y AHORA?"
        ui_box_opt n "Nueva búsqueda"
        ui_box_opt h "Historial"
        ui_box_opt 0 "Menú principal"
        ui_box_close
        op="$(_menu_read)"
        case "$op" in
            # Ventana redimensionada: se vuelve a dibujar la ficha al ancho nuevo
            __R__) _menu_header; [[ -n "${JANUS_LAST_RUN:-}" ]] && card_show "$JANUS_LAST_RUN" ;;
            n|N) _menu_search auto; return ;;
            h|H) _menu_history; return ;;
            *) return ;;
        esac
    done
}

# Muestra algo (una ficha, una tabla) y espera Enter; si cambia el tamaño, lo vuelve a dibujar
_menu_show() {
    "$@"
    while true; do
        printf '\n' >&2
        [[ "$(UI_ASK_RESIZE=1 ui_ask "Enter para continuar")" == __R__ ]] || return 0
        _menu_header; "$@"
    done
}

_menu_search_file() {
    _menu_header
    ui_box_open "BUSCAR UNA LISTA"
    ui_box_line " Un teléfono, email o usuario por línea (se pueden mezclar)."
    ui_box_line " ${C_GRY}Las líneas vacías y las que empiezan por # se ignoran. TAB completa rutas.${C_RST}"
    ui_box_close
    local f; f="$(ui_ask "Ruta del fichero")"; f="${f/#\~/$HOME}"
    [[ -z "$f" ]] && return
    [[ -r "$f" ]] || { ui_err "No puedo leer $f"; ui_pause; return; }
    ui_info "$(grep -cvE '^\s*(#|$)' "$f") objetivos en $f"
    ui_confirm "¿Empezar?" s && cmd_scan -i "$f"
    ui_pause
}

_menu_history() {
    local op
    while true; do
        _menu_header
        history_list 25
        printf '\n' >&2
        ui_box_open "HISTORIAL"
        ui_box_line " Escribe el ${C_BOLD}nº${C_RST} de una búsqueda para ver su ficha"
        ui_box_opt b "Borrar todo el historial"
        ui_box_opt 0 "Volver"
        ui_box_close
        op="$(_menu_read)"
        case "$op" in
            __R__) ;;                         # ventana redimensionada: se redibuja
            0|"") return ;;
            b|B) history_clear; ui_pause ;;
            *) if [[ "$op" =~ ^[0-9]+$ ]]; then _menu_header; _menu_show history_show "$op"; else _menu_bad; fi ;;
        esac
    done
}

# =============================================================================
#  CONFIGURACIÓN
# =============================================================================
_menu_keys() {
    local n
    while true; do
        _menu_header
        ui_box_open "API KEYS"
        ui_box_line " ${C_GRY}Opcionales. Sin ninguna, Janus ya busca en fuentes abiertas.${C_RST}"
        ui_box_sep
        ui_box_opt 1 "Ver estado"
        ui_box_opt 2 "Añadir o cambiar una clave"
        ui_box_opt 3 "Eliminar una clave"
        ui_box_opt 4 "Dónde conseguir cada clave"
        ui_box_sep
        ui_box_opt 0 "Volver"
        ui_box_close
        case "$(_menu_read)" in
            1) config_list_keys; ui_pause ;;
            2) n="$(ui_ask "Nombre (ej: HIBP_API_KEY)")"
               [[ -n "$n" ]] && { local v; v="$(ui_ask_secret "Valor")"; [[ -n "$v" ]] && config_set_key "$n" "$v"; }
               ui_pause ;;
            3) n="$(ui_ask "Nombre")"; [[ -n "$n" ]] && config_unset_key "$n"; ui_pause ;;
            4) config_keys_info; ui_pause ;;
            __R__) ;;                         # ventana redimensionada: se redibuja
            0|"") return ;;
            *) _menu_bad ;;
        esac
    done
}

_menu_nkeys() {
    local nk=0 name
    while IFS='|' read -r name _; do [[ -z "$name" || "$name" == \#* ]] && continue; apikey_has "$name" && (( nk++ )); done <"$APIKEYS_CATALOG"
    printf '%s' "$nk"
}
_menu_toggle() { if (( ${!1} )); then printf -v "$1" 0; else printf -v "$1" 1; fi; export "$1"; }
_onoff() { if (( $1 )); then printf '%s' "$(ui_badge "${2:-$B_GRN}" "ON")"; else printf '%s' "$(ui_badge "$B_GRY" "OFF")"; fi; }

_menu_settings() {
    local v
    while true; do
        _menu_header
        ui_box_open "AJUSTES"
        ui_box_opt 1 "Modo activo           $(_onoff "$JANUS_ACTIVE" "$B_RED")" "holehe y SMTP siempre"
        ui_box_opt 2 "Tor                   $(_onoff "$JANUS_USE_TOR" "$B_MAG")"
        ui_box_opt 3 "Proxy                 ${C_BOLD}${JANUS_PROXY:-ninguno}${C_RST}"
        ui_box_opt 4 "Región telefónica     ${C_BOLD}${JANUS_PHONE_REGION:-ES}${C_RST}" "números sin prefijo"
        ui_box_opt 5 "Búsqueda de usuarios  ${C_BOLD}${JANUS_USER_DEPTH:-normal}${C_RST}" "exhaustiva = 3000+ sitios"
        ui_box_opt 6 "Detalle por módulo    $(_onoff "$JANUS_VERBOSE")"
        ui_box_opt 7 "Caché de peticiones   $(_onoff "$JANUS_USE_CACHE")"
        ui_box_sep
        ui_box_opt 8 "API keys              ${C_BOLD}$(_menu_nkeys) configuradas${C_RST}" "HIBP, LeakCheck, GitHub…"
        ui_box_opt 9 "Seguir usuarios bios  $(_onoff "$JANUS_RECURSE")" "usuarios enlazados (más lento)"
        ui_box_sep
        ui_box_opt s "Guardar como predeterminados"
        ui_box_opt 0 "Volver"
        ui_box_close
        case "$(_menu_read)" in
            1) _menu_toggle JANUS_ACTIVE ;;
            2) _menu_toggle JANUS_USE_TOR
               (( JANUS_USE_TOR )) && ! platform_tor_running && { ui_warn "Tor no está arrancado: $(platform_tor_start_hint)"; ui_pause; } ;;
            3) JANUS_PROXY="$(ui_ask "Proxy (vacío = ninguno, ej: socks5h://127.0.0.1:1080)" "")"; export JANUS_PROXY ;;
            4) v="$(ui_ask "Código de país de 2 letras (ES, MX, AR, CO, US…)" "${JANUS_PHONE_REGION:-ES}")"
               [[ "${v^^}" =~ ^[A-Z]{2}$ ]] && JANUS_PHONE_REGION="${v^^}" && export JANUS_PHONE_REGION ;;
            5) if [[ "${JANUS_USER_DEPTH:-normal}" == normal ]]; then JANUS_USER_DEPTH=exhaustiva; else JANUS_USER_DEPTH=normal; fi; export JANUS_USER_DEPTH ;;
            6) _menu_toggle JANUS_VERBOSE ;;
            7) _menu_toggle JANUS_USE_CACHE ;;
            8) _menu_keys ;;
            9) _menu_toggle JANUS_RECURSE ;;
            s|S)
                config_set_option JANUS_USE_TOR "$JANUS_USE_TOR"
                config_set_option JANUS_PROXY "$JANUS_PROXY"
                config_set_option JANUS_PHONE_REGION "${JANUS_PHONE_REGION:-ES}"
                config_set_option JANUS_USE_CACHE "$JANUS_USE_CACHE"
                config_set_option JANUS_USER_DEPTH "${JANUS_USER_DEPTH:-normal}"
                config_set_option JANUS_RECURSE "${JANUS_RECURSE:-0}"
                ui_pause ;;
            __R__) ;;                         # ventana redimensionada: se redibuja
            0|"") return ;;
            *) _menu_bad ;;
        esac
    done
}

_menu_diag() {
    while true; do
        _menu_header
        ui_box_open "DIAGNÓSTICO"
        ui_box_opt 1 "Diagnóstico completo"
        ui_box_opt 2 "Dependencias"
        ui_box_opt 3 "Instalar lo que falta"
        ui_box_opt 4 "Módulos disponibles"
        ui_box_opt 5 "Red e IP de salida"
        ui_box_opt 6 "Actualizar WhatsMyName" "base de sitios de usuarios"
        ui_box_sep
        ui_box_opt 0 "Volver"
        ui_box_close
        case "$(_menu_read)" in
            1) platform_info; deps_check; deps_power; config_list_keys; net_check; ui_pause ;;
            2) deps_check; deps_power; ui_pause ;;
            3) deps_install; ui_pause ;;
            4) modules_list; ui_pause ;;
            5) net_check; ui_pause ;;
            6) wmn_dataset --force >/dev/null && ui_ok "WhatsMyName: $(py_run wmn info "$(wmn_file)")" || ui_err "No se pudo descargar"; ui_pause ;;
            __R__) ;;                         # ventana redimensionada: se redibuja
            0|"") return ;;
            *) _menu_bad ;;
        esac
    done
}
