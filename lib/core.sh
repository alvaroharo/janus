#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/core.sh
#  Variables globales, rutas, comprobaciones de entorno y gestión de señales.
# =============================================================================

# Evita cargar la librería dos veces
[[ -n "${_JANUS_CORE_LOADED:-}" ]] && return 0
_JANUS_CORE_LOADED=1

readonly JANUS_NAME="Janus"
readonly JANUS_VERSION="2.5.3"

# --- Comprobación de versión de Bash (necesitamos >= 4.4: wait -n, ${var@Q}, arrays asociativos)
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
    printf 'Janus requiere Bash >= 4.4 (tienes %s)\n' "$BASH_VERSION" >&2
    exit 1
fi

# --- Rutas de instalación (JANUS_ROOT lo fija el entrypoint)
: "${JANUS_ROOT:?JANUS_ROOT no definido}"
readonly JANUS_LIB="$JANUS_ROOT/lib"
readonly JANUS_MODULES_DIR="$JANUS_ROOT/modules"
readonly JANUS_PY_DIR="$JANUS_ROOT/py"
readonly JANUS_SHARE="$JANUS_ROOT/data"

# Todo lo que crea Janus (logs, caché, casos, temporales) es solo para tu usuario:
# contiene a quién investigas y las respuestas de las APIs
umask 077

# --- Rutas de usuario (XDG). Se pueden sobreescribir con JANUS_HOME.
if [[ -n "${JANUS_HOME:-}" ]]; then
    JANUS_CONFIG_DIR="$JANUS_HOME/config"
    JANUS_DATA_DIR="$JANUS_HOME/data"
    JANUS_CACHE_DIR="$JANUS_HOME/cache"
else
    JANUS_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/janus"
    JANUS_DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/janus"
    JANUS_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/janus"
fi
JANUS_CASES_DIR="$JANUS_DATA_DIR/cases"
JANUS_LOG_DIR="$JANUS_DATA_DIR/logs"
JANUS_VENV="$JANUS_DATA_DIR/venv"
JANUS_BIN_DIR="$JANUS_DATA_DIR/bin"          # binarios descargados por Janus (p.ej. jq estático)
# También la carpeta de binarios de la instalación normal del usuario: así el jq que
# descargó Janus sirve aunque se use otro JANUS_HOME (pruebas, casos aislados)
for _b in "$JANUS_BIN_DIR" "${XDG_DATA_HOME:-$HOME/.local/share}/janus/bin"; do
    [[ -d "$_b" && ":$PATH:" != *":$_b:"* ]] && PATH="$PATH:$_b"
done
unset _b
[[ ":$PATH:" == *":$JANUS_BIN_DIR:"* ]] || PATH="$JANUS_BIN_DIR:$PATH"
export PATH
JANUS_CONF_FILE="$JANUS_CONFIG_DIR/janus.conf"
JANUS_KEYS_FILE="$JANUS_CONFIG_DIR/apikeys.conf"
JANUS_STATE_FILE="$JANUS_CONFIG_DIR/state"

# --- Valores por defecto de ejecución (pueden cambiarse en janus.conf o por CLI)
JANUS_THREADS="${JANUS_THREADS:-10}"
JANUS_TIMEOUT="${JANUS_TIMEOUT:-15}"
JANUS_RETRIES="${JANUS_RETRIES:-2}"
JANUS_RATE_DELAY="${JANUS_RATE_DELAY:-0.5}"   # segundos mínimos entre peticiones al mismo host
JANUS_CACHE_TTL="${JANUS_CACHE_TTL:-3600}"    # segundos
JANUS_USE_CACHE="${JANUS_USE_CACHE:-1}"
JANUS_PROXY="${JANUS_PROXY:-}"
JANUS_USE_TOR="${JANUS_USE_TOR:-0}"
JANUS_TOR_PROXY="${JANUS_TOR_PROXY:-socks5h://127.0.0.1:9050}"
JANUS_UA_MODE="${JANUS_UA_MODE:-rotate}"      # rotate | fixed
JANUS_UA_FIXED="${JANUS_UA_FIXED:-Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0}"
JANUS_VERBOSE="${JANUS_VERBOSE:-0}"
JANUS_QUIET="${JANUS_QUIET:-0}"
JANUS_COLOR="${JANUS_COLOR:-auto}"
JANUS_JSON_OUT="${JANUS_JSON_OUT:-0}"
JANUS_CASE="${JANUS_CASE:-}"
JANUS_PHONE_REGION="${JANUS_PHONE_REGION:-ES}"     # región para teléfonos sin prefijo internacional
JANUS_RECURSE="${JANUS_RECURSE:-0}"               # usuarios: seguir los enlazados en las bios (1 salto)
JANUS_RECURSE_MAX="${JANUS_RECURSE_MAX:-3}"
JANUS_CONTROL_CHECK="${JANUS_CONTROL_CHECK:-1}"   # usuarios: repetir cada acierto con un usuario inexistente
JANUS_PROFILE_META="${JANUS_PROFILE_META:-1}"     # usuarios: abrir perfiles de sherlock/maigret y leer sus datos
JANUS_CORRELATE="${JANUS_CORRELATE:-1}"           # usuarios: agrupar perfiles de la misma persona
JANUS_CFFI="${JANUS_CFFI:-1}"                     # usuarios: 2º intento con curl_cffi si está instalado
JANUS_USER_DEPTH="${JANUS_USER_DEPTH:-normal}"     # normal | exhaustiva (maigret en todos sus sitios)

# --- Directorio temporal de la sesión
JANUS_TMP=""

core_init_dirs() {
    local d
    for d in "$JANUS_CONFIG_DIR" "$JANUS_DATA_DIR" "$JANUS_CASES_DIR" \
             "$JANUS_LOG_DIR" "$JANUS_CACHE_DIR" "$JANUS_CACHE_DIR/http" \
             "$JANUS_CACHE_DIR/rate"; do
        [[ -d "$d" ]] || mkdir -p "$d" || { printf 'No se pudo crear %s\n' "$d" >&2; return 1; }
    done
    # También en instalaciones antiguas, creadas con permisos abiertos (755/644)
    chmod 700 "$JANUS_CONFIG_DIR" "$JANUS_DATA_DIR" "$JANUS_CACHE_DIR" "$JANUS_LOG_DIR" "$JANUS_CASES_DIR" 2>/dev/null || true
    JANUS_TMP="$(mktemp -d "${TMPDIR:-/tmp}/janus.XXXXXX")" || return 1
    export JANUS_TMP
}

# Mantenimiento (como mucho una vez por hora, en el proceso principal):
#   - borra la caché HTTP caducada (JANUS_CACHE_TTL)
#   - borra los logs de más de JANUS_LOG_DAYS días (30) y rota el de hoy si pasa de 5 MB
core_housekeeping() {
    local stamp="$JANUS_CACHE_DIR/.housekeeping" mins
    [[ -f "$stamp" ]] && (( $(now_epoch) - $(stat -c %Y "$stamp" 2>/dev/null || echo 0) < 3600 )) && return 0
    : >"$stamp" 2>/dev/null || return 0
    mins=$(( (JANUS_CACHE_TTL + 59) / 60 ))
    find "$JANUS_CACHE_DIR/http" -type f -mmin "+$mins" -delete 2>/dev/null
    find "$JANUS_CACHE_DIR/http" -mindepth 1 -type d -empty -delete 2>/dev/null
    find "$JANUS_LOG_DIR" -type f -name '*.log*' -mtime "+${JANUS_LOG_DAYS:-30}" -delete 2>/dev/null
    local f; for f in "$JANUS_LOG_DIR"/janus-*.log; do
        [[ -f "$f" ]] && (( $(stat -c %s "$f") > 5242880 )) && mv -f "$f" "$f.1"
    done
    return 0
}

# --- Limpieza y señales
_janus_children_kill() {
    local pids
    pids="$(jobs -pr 2>/dev/null)"
    [[ -n "$pids" ]] && kill $pids 2>/dev/null
    return 0
}

core_cleanup() {
    declare -F _janus_restore_tty >/dev/null && _janus_restore_tty
    [[ -t 2 ]] && printf '\e[?25h' >&2     # el cursor vuelve siempre (también con Ctrl+C)
    _janus_children_kill
    [[ -n "$JANUS_TMP" && -d "$JANUS_TMP" && "$JANUS_TMP" == */janus.* ]] && rm -rf -- "$JANUS_TMP"
}

core_on_interrupt() {
    printf '\n' >&2
    declare -F log_warn >/dev/null && log_warn "Interrumpido por el usuario (Ctrl+C)"
    core_cleanup
    exit 130
}

core_setup_traps() {
    trap core_cleanup EXIT
    trap core_on_interrupt INT TERM
}

# --- Utilidades básicas
die() {
    if declare -F log_error >/dev/null; then log_error "$*"; else printf 'ERROR: %s\n' "$*" >&2; fi
    exit 1
}

have() { command -v "$1" >/dev/null 2>&1; }

now_iso() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }
now_epoch() { date +%s; }

# Normaliza un string para usarlo como nombre de fichero/carpeta
slugify() {
    local s="${1,,}"
    s="${s//[^a-z0-9._@+-]/_}"
    s="${s##_}"; s="${s%%_}"
    printf '%s' "${s:0:120}"
}

# Comprueba si un elemento está en una lista separada por comas
in_csv() {
    local needle="$1" hay=",$2,"
    [[ "$hay" == *",$needle,"* ]]
}

# Ejecuta la función/comando con un límite de concurrencia global.
# Uso: pool_init N ; pool_run cmd args... ; pool_wait
_POOL_MAX=1
pool_init() { _POOL_MAX="${1:-$JANUS_THREADS}"; (( _POOL_MAX < 1 )) && _POOL_MAX=1; return 0; }
pool_run() {
    while (( $(jobs -pr | wc -l) >= _POOL_MAX )); do
        wait -n 2>/dev/null || true
    done
    "$@" &
}
pool_wait() { wait; }
