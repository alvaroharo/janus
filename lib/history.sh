#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/history.sh
#  Historial de búsquedas: cada búsqueda es una carpeta runs/<fecha>_<objetivo>
#  dentro de un caso. Permite listarlas y volver a mostrar su ficha.
# =============================================================================
[[ -n "${_JANUS_HISTORY_LOADED:-}" ]] && return 0
_JANUS_HISTORY_LOADED=1

# Imprime las búsquedas (más recientes primero): ruta<TAB>fecha<TAB>tipo<TAB>objetivo<TAB>datos
_history_rows() {
    local d s
    shopt -s nullglob
    for d in "$JANUS_CASES_DIR"/*/runs/*/; do
        d="${d%/}"
        s=( "$d"/*/status.json ); (( ${#s[@]} )) || continue
        jq -rs --arg d "$d" --arg n "$(basename "$d")" \
            '"\($d)\t\($n[0:4])-\($n[4:6])-\($n[6:8]) \($n[9:11]):\($n[11:13])\t\(.[0].target_type)\t\(.[0].target)\t\(map(.findings)|add)"' "${s[@]}" 2>/dev/null
    done | sort -t$'\t' -k2,2r
    shopt -u nullglob
}

history_list() {
    local n="${1:-30}" rows=() i=0 path date type target nf label
    while IFS=$'\t' read -r path date type target nf; do
        (( i++ )); (( i > n )) && break
        case "$type" in phone) label="${C_GRN}teléfono${C_RST}" ;; email) label="${C_BLU}email${C_RST}" ;; username) label="${C_VIO}usuario${C_RST}" ;; *) label="$type" ;; esac
        rows+=("${C_BOLD}$i${C_RST}|$date|$label|$target|$nf")
    done < <(_history_rows)
    if (( ${#rows[@]} == 0 )); then ui_info "Todavía no hay búsquedas. Prueba: janus +34600123456"; return 0; fi
    ui_section "Historial (${#rows[@]})"
    ui_table "Nº|FECHA|TIPO|OBJETIVO|DATOS" "${rows[@]}"
    printf '\n  %sVer una ficha: janus ver <nº>%s\n' "$C_GRY" "$C_RST" >&2
}

history_path() {   # history_path <nº> -> ruta de la búsqueda
    local n="${1:-1}" i=0 path rest
    [[ "$n" =~ ^[0-9]+$ ]] || return 1
    while IFS=$'\t' read -r path rest; do
        (( ++i == n )) && { printf '%s' "$path"; return 0; }
    done < <(_history_rows)
    return 1
}

history_show() {
    local p; p="$(history_path "${1:-1}")" || { log_error "No existe la búsqueda nº ${1:-1} (janus historial)"; return 1; }
    card_show "$p" "${1:-1}"
}

# Lista las búsquedas en buscadores preparadas para una búsqueda del historial
history_dorks() {
    local p f; p="$(history_path "${1:-1}")" || { log_error "No existe la búsqueda nº ${1:-1}"; return 1; }
    f="$p/dorks/dorks.tsv"
    [[ -s "$f" ]] || { ui_info "Esa búsqueda no tiene dorks"; return 0; }
    ui_section "Búsquedas preparadas · $(jq -r .target "$p"/*/status.json 2>/dev/null | head -1)"
    local cat q g b d
    while IFS=$'\t' read -r cat q g b d; do
        printf '\n  %s◆ %s%s\n  %s%s%s\n  %sGoogle%s %s\n  %sBing%s   %s\n' "$C_CYN" "$cat" "$C_RST" "$C_GRY" "$q" "$C_RST" \
            "$C_GRY" "$C_RST" "$g" "$C_GRY" "$C_RST" "$b" >&2
    done <"$f"
    printf '\n' >&2
}

# Borra todo el historial (con confirmación)
history_clear() {
    ui_confirm "¿Borrar TODAS las búsquedas guardadas?" n || return 0
    local d; for d in "$JANUS_CASES_DIR"/*/runs; do [[ "$d" == "$JANUS_CASES_DIR"/* ]] && rm -rf -- "$d" && mkdir -p "$d"; done
    rm -f "$JANUS_CASES_DIR"/*/findings.jsonl "$JANUS_CASES_DIR"/*/targets.tsv
    log_ok "Historial borrado"
}
