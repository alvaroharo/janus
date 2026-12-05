#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/log.sh
#  Log a fichero (global y por caso) con niveles + eco en pantalla.
# =============================================================================
[[ -n "${_JANUS_LOG_LOADED:-}" ]] && return 0
_JANUS_LOG_LOADED=1

JANUS_LOG_FILE=""
JANUS_LOG_LEVEL="${JANUS_LOG_LEVEL:-INFO}"   # DEBUG | INFO | WARN | ERROR

_log_level_num() {
    case "${1^^}" in
        DEBUG) echo 10 ;; INFO) echo 20 ;; WARN) echo 30 ;; ERROR) echo 40 ;; *) echo 20 ;;
    esac
}

log_init() {
    JANUS_LOG_FILE="$JANUS_LOG_DIR/janus-$(date +%Y%m%d).log"
    touch "$JANUS_LOG_FILE" 2>/dev/null || JANUS_LOG_FILE=""
    (( JANUS_VERBOSE )) && JANUS_LOG_LEVEL="DEBUG"
    return 0
}

_log_write() {
    local level="$1"; shift
    local msg="$*"
    (( $(_log_level_num "$level") < $(_log_level_num "$JANUS_LOG_LEVEL") )) && return 0
    local line
    printf -v line '%s [%-5s] [pid:%s] %s' "$(now_iso)" "$level" "$BASHPID" "$msg"
    # Quita secuencias de color
    line="$(sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' <<<"$line")"
    [[ -n "$JANUS_LOG_FILE" ]] && printf '%s\n' "$line" >>"$JANUS_LOG_FILE"
    if [[ -n "${JANUS_CASE_DIR:-}" && -d "$JANUS_CASE_DIR" ]]; then
        printf '%s\n' "$line" >>"$JANUS_CASE_DIR/case.log"
    fi
    return 0
}

log_debug() { _log_write DEBUG "$*"; ui_debug "$*"; }
log_info()  { _log_write INFO  "$*"; ui_info  "$*"; }
log_ok()    { _log_write INFO  "$*"; ui_ok    "$*"; }
log_warn()  { _log_write WARN  "$*"; ui_warn  "$*"; }
log_error() { _log_write ERROR "$*"; ui_err   "$*"; }
# Solo a fichero (para no ensuciar la pantalla)
log_file()  { _log_write "${2:-INFO}" "$1"; }
