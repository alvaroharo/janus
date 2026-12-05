#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/platform.sh
#  Detección de plataforma (Kali nativo, WSL1/WSL2, Docker) y ajustes.
# =============================================================================
[[ -n "${_JANUS_PLATFORM_LOADED:-}" ]] && return 0
_JANUS_PLATFORM_LOADED=1

JANUS_PLATFORM="linux"     # linux | wsl1 | wsl2 | docker
JANUS_DISTRO="desconocida"
JANUS_HAS_SYSTEMD=0

platform_detect() {
    if [[ -r /etc/os-release ]]; then
        JANUS_DISTRO="$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-$ID}")"
    fi
    if [[ -n "${WSL_DISTRO_NAME:-}" ]] || grep -qi microsoft /proc/version 2>/dev/null; then
        if [[ -n "${WSL_INTEROP:-}" ]] || grep -qi 'microsoft-standard\|WSL2' /proc/version 2>/dev/null; then
            JANUS_PLATFORM="wsl2"
        else
            JANUS_PLATFORM="wsl1"
        fi
    elif [[ -f /.dockerenv ]]; then
        JANUS_PLATFORM="docker"
    fi
    [[ -d /run/systemd/system ]] && JANUS_HAS_SYSTEMD=1
    export JANUS_PLATFORM JANUS_DISTRO JANUS_HAS_SYSTEMD
}

is_wsl() { [[ "$JANUS_PLATFORM" == wsl* ]]; }

# Avisos al arrancar (una vez por sesión, solo si aplican)
platform_warnings() {
    is_wsl || return 0
    if [[ "$JANUS_PLATFORM" == wsl1 ]]; then
        log_warn "Estás en WSL1: nmap y algunas herramientas de red no funcionan bien. Convierte la distro: wsl --set-version <distro> 2"
    fi
    case "$PWD/" in
        /mnt/[a-z]/*) log_warn "Estás en una ruta de Windows ($PWD): irá lento. Trabaja dentro de Linux (~/)" ;;
    esac
    if [[ "$JANUS_DATA_DIR" == /mnt/[a-z]/* || "$JANUS_CONFIG_DIR" == /mnt/[a-z]/* ]]; then
        log_warn "Los datos de Janus están en una unidad de Windows: los permisos 600 de las API keys no se aplican"
    fi
    return 0
}

# Comando para arrancar Tor según la plataforma
platform_tor_start_hint() {
    if (( JANUS_HAS_SYSTEMD )); then printf 'sudo systemctl start tor'
    else printf 'sudo service tor start   (o: tor &)'; fi
}

# ¿Está Tor escuchando?
platform_tor_running() {
    local hp="${JANUS_TOR_PROXY#*://}" host port
    host="${hp%:*}"; port="${hp##*:}"
    (exec 3<>"/dev/tcp/$host/$port") 2>/dev/null
}

# Abre un fichero (informes). En WSL usa el navegador/visor de Windows.
platform_open() {
    local f="$1"
    if is_wsl; then
        if have wslview; then wslview "$f" >/dev/null 2>&1 &
        elif have explorer.exe; then explorer.exe "$(wslpath -w "$f" 2>/dev/null || printf '%s' "$f")" >/dev/null 2>&1 &
        else return 1; fi
    elif [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && have xdg-open; then
        xdg-open "$f" >/dev/null 2>&1 &
    else
        return 1
    fi
}

platform_info() {
    ui_section "Plataforma"
    ui_kv "Distribución" "$JANUS_DISTRO"
    ui_kv "Entorno" "$JANUS_PLATFORM$(is_wsl && printf ' (%s)' "${WSL_DISTRO_NAME:-}")"
    ui_kv "systemd" "$( (( JANUS_HAS_SYSTEMD )) && echo sí || echo no)"
    ui_kv "Bash" "$BASH_VERSION"
    ui_kv "Kernel" "$(uname -r)"
    if platform_tor_running; then ui_kv "Tor" "${C_GRN}escuchando en ${JANUS_TOR_PROXY#*://}${C_RST}"
    else ui_kv "Tor" "no activo  ->  $(platform_tor_start_hint)"; fi
}
