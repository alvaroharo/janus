#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/case.sh
#  Gestión de casos / investigaciones. Cada caso es una carpeta autocontenida:
#    cases/<caso>/case.json      metadatos
#    cases/<caso>/targets.tsv    objetivos (tipo \t valor \t fecha)
#    cases/<caso>/findings.jsonl hallazgos de todos los módulos
#    cases/<caso>/runs/...       salidas crudas por ejecución
#    cases/<caso>/case.log       bitácora del caso
# =============================================================================
[[ -n "${_JANUS_CASE_LOADED:-}" ]] && return 0
_JANUS_CASE_LOADED=1

JANUS_CASE_DIR="${JANUS_CASE_DIR:-}"

case_valid_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]]; }
case_path() { printf '%s/%s' "$JANUS_CASES_DIR" "$1"; }
case_exists() { [[ -f "$(case_path "$1")/case.json" ]]; }

case_new() {
    local name="$1" desc="${2:-}" dir
    case_valid_name "$name" || { log_error "Nombre de caso inválido (letras, números, . _ -; máx 64)"; return 1; }
    case_exists "$name" && { log_error "El caso '$name' ya existe"; return 1; }
    dir="$(case_path "$name")"
    mkdir -p "$dir/runs" || return 1
    chmod 700 "$dir"
    jq -n --arg n "$name" --arg d "$desc" --arg c "$(now_iso)" --arg o "${USER:-$(id -un 2>/dev/null || echo unknown)}@$(hostname 2>/dev/null || echo localhost)" \
        --arg v "$JANUS_VERSION" \
        '{name:$n, description:$d, created:$c, operator:$o, janus_version:$v, tags:[]}' >"$dir/case.json"
    : >"$dir/findings.jsonl"; : >"$dir/targets.tsv"
    log_ok "Caso '$name' creado en $dir"
    case_use "$name"
}

case_use() {
    local name="$1"
    case_exists "$name" || { log_error "El caso '$name' no existe (janus case list)"; return 1; }
    JANUS_CASE="$name"
    JANUS_CASE_DIR="$(case_path "$name")"
    export JANUS_CASE JANUS_CASE_DIR
    state_set current_case "$name"
    log_file "Caso activo: $name"
    return 0
}

# Garantiza que hay un caso activo; si no, crea uno con fecha
case_ensure() {
    if [[ -n "$JANUS_CASE" ]]; then
        case_exists "$JANUS_CASE" || case_new "$JANUS_CASE" "Creado automáticamente" >/dev/null || return 1
        case_use "$JANUS_CASE"; return
    fi
    local cur; cur="$(state_get current_case)"
    if [[ -n "$cur" ]] && case_exists "$cur"; then case_use "$cur"; return; fi
    # Por defecto todas las búsquedas van a un único caso «investigaciones»
    local auto="investigaciones"
    if case_exists "$auto"; then case_use "$auto"; else case_new "$auto" "Búsquedas de Janus" >/dev/null 2>&1 && case_use "$auto"; fi
}

case_load_current() {
    local cur; cur="${JANUS_CASE:-$(state_get current_case)}"
    if [[ -n "$cur" ]] && case_exists "$cur"; then
        JANUS_CASE="$cur"; JANUS_CASE_DIR="$(case_path "$cur")"; export JANUS_CASE JANUS_CASE_DIR
    fi
    return 0
}

case_add_target() {
    local value="$1" type="$2"
    [[ -n "$JANUS_CASE_DIR" ]] || return 0
    grep -qxF "$type	$value" <(cut -f1,2 "$JANUS_CASE_DIR/targets.tsv" 2>/dev/null) \
        || printf '%s\t%s\t%s\n' "$type" "$value" "$(now_iso)" >>"$JANUS_CASE_DIR/targets.tsv"
}

case_list() {
    ui_section "Casos"
    local d name created nf nt rows=() mark cur
    cur="$(state_get current_case)"
    shopt -s nullglob
    for d in "$JANUS_CASES_DIR"/*/; do
        name="$(basename "$d")"
        [[ -f "$d/case.json" ]] || continue
        created="$(jq -r '.created' "$d/case.json" 2>/dev/null | cut -c1-16)"
        nf="$(wc -l <"$d/findings.jsonl" 2>/dev/null || echo 0)"
        nt="$(wc -l <"$d/targets.tsv" 2>/dev/null || echo 0)"
        mark=" "; [[ "$name" == "$cur" ]] && mark="${C_GRN}●${C_RST}"
        rows+=("$mark|$name|$created|$nt|$nf")
    done
    shopt -u nullglob
    if (( ${#rows[@]} == 0 )); then ui_info "No hay casos. Crea uno: janus case new <nombre>"; return 0; fi
    ui_table " |CASO|CREADO|OBJETIVOS|HALLAZGOS" "${rows[@]}"
}

case_info() {
    local name="${1:-$JANUS_CASE}"
    [[ -n "$name" ]] || { log_error "No hay caso activo"; return 1; }
    case_exists "$name" || { log_error "El caso '$name' no existe"; return 1; }
    local dir; dir="$(case_path "$name")"
    ui_section "Caso: $name"
    ui_kv "Descripción" "$(jq -r '.description // ""' "$dir/case.json")"
    ui_kv "Creado"      "$(jq -r '.created' "$dir/case.json")"
    ui_kv "Operador"    "$(jq -r '.operator' "$dir/case.json")"
    ui_kv "Ruta"        "$dir"
    ui_kv "Ejecuciones" "$(find "$dir/runs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)"
    ui_kv "Tamaño"      "$(du -sh "$dir" 2>/dev/null | cut -f1)"
    if [[ -s "$dir/targets.tsv" ]]; then
        ui_section "Objetivos"
        local rows=() t v ts
        while IFS=$'\t' read -r t v ts; do rows+=("$t|$v|${ts:0:16}"); done <"$dir/targets.tsv"
        ui_table "TIPO|OBJETIVO|AÑADIDO" "${rows[@]}"
    fi
    if [[ -s "$dir/findings.jsonl" ]]; then
        ui_section "Resumen de hallazgos"
        py_run findings summary "$dir/findings.jsonl" >&2 \
            || jq -rs 'group_by(.type)[] | "  \(.[0].type): \(length)"' "$dir/findings.jsonl" >&2
    fi
}

case_delete() {
    local name="$1" dir
    case_exists "$name" || { log_error "El caso '$name' no existe"; return 1; }
    dir="$(case_path "$name")"
    ui_confirm "¿Borrar DEFINITIVAMENTE el caso '$name' y todos sus datos?" n || { ui_info "Cancelado"; return 0; }
    [[ "$dir" == "$JANUS_CASES_DIR"/* ]] || die "Ruta de caso sospechosa: $dir"
    rm -rf -- "$dir"
    [[ "$(state_get current_case)" == "$name" ]] && state_set current_case ""
    log_ok "Caso '$name' eliminado"
}

# Exporta el caso a un .tar.gz con hash SHA-256 (cadena de custodia)
case_export() {
    local name="${1:-$JANUS_CASE}" dest="${2:-$PWD}" out
    case_exists "$name" || { log_error "El caso '$name' no existe"; return 1; }
    out="$dest/janus-${name}-$(date +%Y%m%d-%H%M%S).tar.gz"
    tar -C "$JANUS_CASES_DIR" -czf "$out" "$name" || return 1
    sha256sum "$out" >"$out.sha256"
    log_ok "Caso exportado: $out"
    ui_kv "SHA-256" "$(cut -d' ' -f1 "$out.sha256")"
}

# Busca en los hallazgos del caso: case_search patrón [tipo]
case_search() {
    local pat="$1" type="${2:-}" f="$JANUS_CASE_DIR/findings.jsonl"
    [[ -s "$f" ]] || { ui_info "El caso no tiene hallazgos"; return 0; }
    jq -c --arg p "$pat" --arg t "$type" \
        'select(($t=="" or .type==$t) and ((.value|test($p;"i")) or (.data|tostring|test($p;"i"))))' "$f" \
    | if (( JANUS_JSON_OUT )); then cat; else
        local rows=()
        mapfile -t rows < <(jq -r '"\(.ts[0:16])|\(.module)|\(.type)|\(.value)"')
        ui_table "FECHA|MÓDULO|TIPO|VALOR" "${rows[@]}"
        ui_info "${#rows[@]} coincidencias"
      fi
}
