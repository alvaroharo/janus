#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/runner.sh
#  Proceso aislado que ejecuta UN módulo. Lo lanza modules.sh con timeout.
#  Recibe el contexto por variables de entorno:
#    JANUS_ROOT JANUS_MOD_NAME JANUS_TARGET JANUS_TARGET_TYPE JANUS_MOD_OUT ...
#  Códigos de salida: 0 ok · 1 error · 2 omitido (deps/keys/no aplica)
# =============================================================================
set -o pipefail
MOD_FILE_PATH="$1"
: "${JANUS_ROOT:?}" "${JANUS_MOD_NAME:?}" "${JANUS_TARGET:?}" "${JANUS_MOD_OUT:?}"

# shellcheck source=/dev/null
for _l in core ui log platform config utils deps jobs case; do source "$JANUS_ROOT/lib/$_l.sh"; done
[[ "${JANUS_PARENT_COLOR:-0}" == 1 ]] && JANUS_COLOR=always
ui_setup_colors
JANUS_TMP="$(mktemp -d "${TMPDIR:-/tmp}/janus-mod.XXXXXX")"; export JANUS_TMP
trap 'rm -rf -- "$JANUS_TMP"' EXIT
log_init
config_load_keys

# Helpers disponibles para todos los módulos
skip() { log_warn "[$JANUS_MOD_NAME] Omitido: $*"; printf '%s\n' "$*" >"$JANUS_MOD_OUT/skip_reason"; exit 2; }
fail() { log_error "[$JANUS_MOD_NAME] $*"; exit 1; }
# unverified FUENTE MOTIVO -> esa fuente NO se pudo consultar: su "no hay nada" no vale
# checked FUENTE            -> esa fuente SÍ se consultó (su "no hay nada" es fiable)
# La ficha usa ambos para distinguir "no aparece" de "no se pudo comprobar".
unverified() {
    printf '%s\t%s\n' "$1" "$2" >>"$JANUS_MOD_OUT/unverified.tsv"
    log_warn "[$JANUS_MOD_NAME] Sin comprobar: $1 ($2)"
}
checked() { grep -qxF -- "$1" "$JANUS_MOD_OUT/checked.txt" 2>/dev/null || printf '%s\n' "$1" >>"$JANUS_MOD_OUT/checked.txt"; }
# need_key NOMBRE  -> termina el módulo como "omitido" si falta; luego usa "$(apikey NOMBRE)"
need_key() { apikey_has "$1" || skip "requiere API key $1 (janus config set-key $1 <valor>)"; }

# shellcheck source=/dev/null
source "$MOD_FILE_PATH" || fail "no se pudo cargar el módulo"
declare -F run >/dev/null || fail "el módulo no define run()"

run
exit $?
