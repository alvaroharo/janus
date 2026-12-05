#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/modules.sh
#  Registro de módulos (por cabeceras @meta), selección, ejecución aislada con
#  timeout, paralelismo, salida en bloque y resumen del escaneo.
#
#  Formato de cabecera de un módulo (ver modules/_templates/module.sh):
#    # @name      nombre_unico
#    # @category  domain|network|person|files|web|misc
#    # @targets   domain,url,email,ip,cidr,asn,phone,username,hash,file
#    # @desc      Descripción corta
#    # @deps      dig whois            (comandos necesarios)
#    # @keys      SHODAN_API_KEY       (API keys obligatorias)
#    # @keys_opt  VIRUSTOTAL_API_KEY   (API keys opcionales)
#    # @mode      passive|active       (active = toca directamente el objetivo)
#    # @timeout   300
#    # @version   1.0
#  y define una función run() que usa $JANUS_TARGET / $JANUS_TARGET_TYPE.
# =============================================================================
[[ -n "${_JANUS_MODULES_LOADED:-}" ]] && return 0
_JANUS_MODULES_LOADED=1

declare -gA MOD_FILE=() MOD_CAT=() MOD_TARGETS=() MOD_DESC=() MOD_DEPS=() \
            MOD_KEYS=() MOD_KEYS_OPT=() MOD_MODE=() MOD_TIMEOUT=() MOD_VERSION=()
declare -ga MOD_ORDER=()
declare -gA MOD_DESC_SHORT=([target_profile]="Perfil" [phone_lookup]="Teléfono" [email_validate]="Validación email"
    [email_smtp]="Verificación SMTP" [email_gravatar]="Gravatar" [email_accounts]="Cuentas (holehe)" [leaks]="Filtraciones"
    [username_check]="Perfiles sociales" [github_recon]="GitHub" [dorks]="Dorks")

JANUS_MOD_PARALLEL="${JANUS_MOD_PARALLEL:-4}"
JANUS_ACTIVE="${JANUS_ACTIVE:-0}"
JANUS_MOD_TIMEOUT_DEFAULT="${JANUS_MOD_TIMEOUT_DEFAULT:-300}"

modules_scan() {
    MOD_ORDER=()
    local f line key val name
    shopt -s nullglob globstar
    for f in "$JANUS_MODULES_DIR"/**/*.sh; do
        [[ "$f" == */_templates/* ]] && continue
        name=""
        local -A meta=()
        while IFS= read -r line; do
            [[ "$line" =~ ^#[[:space:]]*@([a-z_]+)[[:space:]]+(.*)$ ]] || { [[ "$line" == \#* || -z "$line" ]] && continue; break; }
            key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
            val="${val%"${val##*[![:space:]]}"}"
            meta["$key"]="$val"
        done <"$f"
        name="${meta[name]:-}"
        [[ -z "$name" ]] && { log_file "Módulo sin @name: $f" WARN; continue; }
        if [[ -n "${MOD_FILE[$name]:-}" ]]; then
            log_file "Módulo duplicado '$name' en $f (ignorado)" WARN; continue
        fi
        MOD_FILE[$name]="$f"
        MOD_CAT[$name]="${meta[category]:-misc}"
        MOD_TARGETS[$name]="${meta[targets]:-}"
        MOD_DESC[$name]="${meta[desc]:-}"
        MOD_DEPS[$name]="${meta[deps]:-}"
        MOD_KEYS[$name]="${meta[keys]:-}"
        MOD_KEYS_OPT[$name]="${meta[keys_opt]:-}"
        MOD_MODE[$name]="${meta[mode]:-passive}"
        MOD_TIMEOUT[$name]="${meta[timeout]:-$JANUS_MOD_TIMEOUT_DEFAULT}"
        MOD_VERSION[$name]="${meta[version]:-1.0}"
        MOD_ORDER+=("$name")
        unset meta
    done
    shopt -u nullglob globstar
    # Orden estable: categoría, nombre
    mapfile -t MOD_ORDER < <(for name in "${MOD_ORDER[@]}"; do printf '%s\t%s\n' "${MOD_CAT[$name]}" "$name"; done | sort | cut -f2)
}

module_exists() { [[ -n "${MOD_FILE[$1]:-}" ]]; }

# Comprueba si el módulo puede ejecutarse. Imprime el motivo si no.
module_check() {
    local m="$1" d k miss_d=() miss_k=()
    for d in ${MOD_DEPS[$m]}; do _dep_present "$d" || miss_d+=("$d"); done
    for k in ${MOD_KEYS[$m]}; do apikey_has "$k" || miss_k+=("$k"); done
    if (( ${#miss_d[@]} )); then printf 'faltan deps: %s' "${miss_d[*]}"; return 1; fi
    if (( ${#miss_k[@]} )); then printf 'faltan keys: %s' "${miss_k[*]}"; return 1; fi
    return 0
}

# ¿Acepta el módulo este tipo de objetivo (directamente o derivado)?
# Imprime "tipo<TAB>valor" a usar.
module_resolve_target() {
    local m="$1" type="$2" target="$3" accepts=",${MOD_TARGETS[$1]},"
    if [[ "$accepts" == *",$type,"* || "$accepts" == *",any,"* ]]; then
        printf '%s\t%s' "$type" "$target"; return 0
    fi
    return 1
}

modules_list() {
    local filter_cat="${1:-}" filter_type="${2:-}" m rows=() st mode keys
    ui_section "Módulos disponibles (${#MOD_ORDER[@]})"
    for m in "${MOD_ORDER[@]}"; do
        [[ -n "$filter_cat" && "${MOD_CAT[$m]}" != "$filter_cat" ]] && continue
        [[ -n "$filter_type" ]] && ! in_csv "$filter_type" "${MOD_TARGETS[$m]}" && continue
        if module_check "$m" >/dev/null; then st="${C_GRN}✔${C_RST}"; else st="${C_YEL}○${C_RST}"; fi
        mode="${MOD_MODE[$m]}"; [[ "$mode" == active ]] && mode="${C_RED}active${C_RST}"
        keys="${MOD_KEYS[$m]:+${C_YEL}key${C_RST}}"
        rows+=("$st|$m|${MOD_CAT[$m]}|${MOD_TARGETS[$m]}|$mode|$keys|${MOD_DESC[$m]}")
    done
    (( ${#rows[@]} )) || { ui_info "No hay módulos que coincidan"; return 0; }
    ui_table " |MÓDULO|CATEGORÍA|OBJETIVOS|MODO|API|DESCRIPCIÓN" "${rows[@]}"
    printf '\n  %s✔ listo  ○ falta dependencia o API key  ·  janus modules info <módulo>%s\n' "$C_GRY" "$C_RST" >&2
}

module_info() {
    local m="$1" why
    module_exists "$m" || { log_error "Módulo desconocido: $m"; return 1; }
    ui_section "Módulo: $m"
    ui_kv "Descripción"    "${MOD_DESC[$m]}"
    ui_kv "Categoría"      "${MOD_CAT[$m]}"
    ui_kv "Objetivos"      "${MOD_TARGETS[$m]}"
    ui_kv "Modo"           "${MOD_MODE[$m]}"
    ui_kv "Dependencias"   "${MOD_DEPS[$m]:-ninguna}"
    ui_kv "API keys"       "${MOD_KEYS[$m]:-ninguna}"
    ui_kv "API keys opc."  "${MOD_KEYS_OPT[$m]:-ninguna}"
    ui_kv "Timeout"        "${MOD_TIMEOUT[$m]}s"
    ui_kv "Versión"        "${MOD_VERSION[$m]}"
    ui_kv "Fichero"        "${MOD_FILE[$m]}"
    if why="$(module_check "$m")"; then ui_kv "Estado" "${C_GRN}listo${C_RST}"; else ui_kv "Estado" "${C_YEL}$why${C_RST}"; fi
}

# -----------------------------------------------------------------------------
#  EJECUCIÓN
# -----------------------------------------------------------------------------
# Ejecuta un módulo en un proceso aislado con timeout. Escribe status.json.
_module_exec() {
    local m="$1" type="$2" target="$3" out="$4" t0 t1 rc nf
    mkdir -p "$out"
    t0="$(date +%s.%N)"
    JANUS_MOD_NAME="$m" JANUS_TARGET="$target" JANUS_TARGET_TYPE="$type" JANUS_MOD_OUT="$out" \
        timeout --kill-after=5 "${MOD_TIMEOUT[$m]}" \
        bash "$JANUS_LIB/runner.sh" "${MOD_FILE[$m]}" >"$out/stdout.log" 2>"$out/console.log"
    rc=$?
    t1="$(date +%s.%N)"
    nf=0; [[ -f "$out/findings.jsonl" ]] && nf="$(wc -l <"$out/findings.jsonl")"
    # Fuentes que no se pudieron consultar (su "no hay nada" no vale) y fuentes consultadas
    local uv='[]' ck='[]'
    [[ -s "$out/unverified.tsv" ]] && uv="$(jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | {source:.[0], reason:(.[1] // "")})' "$out/unverified.tsv")"
    [[ -s "$out/checked.txt" ]] && ck="$(jq -Rsc 'split("\n") | map(select(length > 0))' "$out/checked.txt")"
    jq -n --arg m "$m" --arg t "$target" --arg ty "$type" --argjson rc "$rc" --argjson nf "$nf" \
        --argjson uv "$uv" --argjson ck "$ck" \
        --arg dur "$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.2f", b-a}')" \
        '{module:$m, target:$t, target_type:$ty, rc:$rc, findings:$nf, duration:($dur|tonumber),
          partial:($rc == 0 and ($uv | length) > 0), unverified:$uv, checked:$ck}' >"$out/status.json"
    # JSON en stdout del módulo se reenvía si se pidió --json
    (( JANUS_JSON_OUT )) && [[ -s "$out/findings.jsonl" ]] && cat "$out/findings.jsonl"
    # Volcado ordenado de la salida del módulo (evita mezclar líneas entre módulos)
    (
        flock 8
        if (( ! JANUS_QUIET )); then
            if (( ! JANUS_VERBOSE )); then
                # Vista compacta: una línea por módulo (el detalle va a la ficha final)
                local mk col why=""
                case "$rc" in
                    0) mk="✔"; col="$C_GRN"
                       if [[ "$uv" != '[]' ]]; then   # terminó, pero alguna fuente no respondió
                           mk="◐"; col="$C_YEL"
                           why="sin comprobar: $(jq -r '[.[] | "\(.source) (\(.reason))"] | join(", ")' <<<"$uv")"
                       fi ;;
                    2) mk="○"; col="$C_YEL"
                       why="$(sed 's/\x1b\[[0-9;]*m//g' "$out/console.log" 2>/dev/null | grep -o 'Omitido: .*' | head -1)"; why="${why#Omitido: }"; why="${why:0:44}" ;;
                    124|137) mk="⏱"; col="$C_RED"; why="tiempo agotado" ;;
                    *) mk="✖"; col="$C_RED"; why="$(sed 's/\x1b\[[0-9;]*m//g' "$out/console.log" 2>/dev/null | grep -v '^\s*$' | tail -1 | sed 's/^ *[^ ]* //')"; why="${why:0:44}" ;;
                esac
                local lab="${MOD_DESC_SHORT[$m]:-$m}"; lab+="$(printf '%*s' $(( 20 - $(ui_vwidth "$lab") )) '')"
                local ml
                printf -v ml '%s%s%s %s %s%3s datos · %5ss%s %s%s%s' "$col" "$mk" "$C_RST" "$lab" \
                    "$C_GRY" "$nf" "$(jq -r .duration "$out/status.json")" "$C_RST" "$C_GRY" "$why" "$C_RST"
                ui_bar_clear                                          # quita la barra (aunque se haya partido)
                printf '  %s\n' "$(ui_trunc "$ml" $(( $(ui_cols) - 3 )))" >&2   # nunca parte la línea
            else
            local status_txt cat_col line
                case "$rc" in
                    0)   status_txt="$(ui_badge "$B_GRN" "✔ OK")"
                         [[ "$uv" != '[]' ]] && status_txt="$(ui_badge "$B_YEL" "◐ INCOMPLETO")" ;;
                    2)   status_txt="$(ui_badge "$B_YEL" "○ OMITIDO")" ;;
                    124|137) status_txt="$(ui_badge "$B_RED" "⏱ TIMEOUT")" ;;
                    *)   status_txt="$(ui_badge "$B_RED" "✖ ERROR $rc")" ;;
                esac
                case "${MOD_CAT[$m]}" in
                    domain) cat_col="$C_BLU" ;; web) cat_col="$C_TEA" ;; network) cat_col="$C_ORG" ;;
                    person) cat_col="$C_VIO" ;; files) cat_col="$C_PNK" ;; *) cat_col="$C_GRY" ;;
                esac
                printf -v line '%*s' $(( 56 - $(ui_vwidth "$m$target") )) ''
                printf '\n  %s┌─%s %s%s%s %s→%s %s %s%s%s %s%s%s\n' "$C_GRY" "$C_RST" "$C_BOLD$cat_col" "$m" "$C_RST" \
                    "$C_GRY" "$C_RST" "$target" "$C_GRY$C_DIM" "${line// /─}" "$C_RST" "$cat_col" "${MOD_CAT[$m]}" "$C_RST" >&2
                [[ -s "$out/console.log" ]] && grep -av -e "^Terminated$" -e "Killed" "$out/console.log" \
                    | sed "s#^  #  ${C_GRY}│${C_RST} #" >&2
                printf '  %s└─%s %s %s%s hallazgos · %ss%s\n' "$C_GRY" "$C_RST" "$status_txt" "$C_GRY" "$nf" \
                    "$(jq -r .duration "$out/status.json")" "$C_RST" >&2
            fi
        fi
    ) 8>"$JANUS_TMP/.console.lock"
    log_file "Módulo $m sobre $target terminó rc=$rc hallazgos=$nf"
}

# modules_run_scan TARGET [lista_modulos] [categoria]
modules_run_scan() {
    local raw_target="$1" sel_mods="${2:-}" sel_cat="${3:-}"
    local type target
    type="$(detect_target_type "$raw_target")"
    [[ "$type" == unknown ]] && { log_error "No reconozco el tipo de objetivo: $(ui_trunc "$raw_target" 40)"; return 1; }
    [[ -n "${JANUS_FORCE_TYPE:-}" ]] && type="$JANUS_FORCE_TYPE"
    target="$(normalize_target "$raw_target" "$type")"

    case_ensure || return 1
    case_add_target "$target" "$type"

    local run_id run_dir
    run_id="$(date +%Y%m%d-%H%M%S)_$(slugify "$target")"
    run_dir="$JANUS_CASE_DIR/runs/$run_id"
    mkdir -p "$run_dir"

    local tlabel; case "$type" in phone) tlabel="teléfono" ;; email) tlabel="email" ;; username) tlabel="usuario" ;; *) tlabel="$type" ;; esac
    if (( ! JANUS_QUIET )); then
        printf '\n  %s◆%s Investigando %s%s%s %s  %s %s\n' "$C_CYN" "$C_RST" "$C_BOLD$C_WHT" "$target" "$C_RST" \
            "$(ui_badge "$B_CYN" "$tlabel")" \
            "$( (( JANUS_ACTIVE )) && ui_badge "$B_RED" "ACTIVO" || ui_badge "$B_GRN" "PASIVO")" \
            "$( (( JANUS_USE_TOR )) && ui_badge "$B_MAG" "TOR" || { [[ -n "$JANUS_PROXY" ]] && ui_badge "$B_VIO" "PROXY"; } )" >&2
    fi

    # Selección de módulos
    local m resolved why sel=() skipped=()
    for m in "${MOD_ORDER[@]}"; do
        if [[ -n "$sel_mods" ]]; then in_csv "$m" "$sel_mods" || continue; fi
        [[ -n "$sel_cat" && "${MOD_CAT[$m]}" != "$sel_cat" ]] && continue
        resolved="$(module_resolve_target "$m" "$type" "$target")" || {
            [[ -n "$sel_mods" ]] && skipped+=("$m|no acepta objetivos de tipo '$type'"); continue; }
        if [[ "${MOD_MODE[$m]}" == active ]] && (( ! JANUS_ACTIVE )); then
            skipped+=("$m|módulo activo (usa --active)"); continue
        fi
        if ! why="$(module_check "$m")"; then skipped+=("$m|$why"); continue; fi
        sel+=("$m	$resolved")
    done
    # Módulos pedidos que no existen
    if [[ -n "$sel_mods" ]]; then
        local IFS=,; for m in $sel_mods; do module_exists "$m" || skipped+=("$m|no existe"); done; unset IFS
    fi

    if (( ${#skipped[@]} && JANUS_VERBOSE )); then
        ui_section "Módulos omitidos"
        ui_table "MÓDULO|MOTIVO" "${skipped[@]}"
    fi
    (( ${#sel[@]} )) || { log_warn "Ningún módulo aplicable para este objetivo"; return 1; }
    (( JANUS_VERBOSE )) && ui_kv "Módulos" "${#sel[@]} en cola (paralelo: $JANUS_MOD_PARALLEL)"
    (( JANUS_QUIET )) || printf '\n' >&2
    log_file "Escaneo $run_id: $target ($type) con ${#sel[@]} módulos"

    # Lanzamiento en paralelo
    local entry mt mv t0=$SECONDS
    local prog_pid=""
    if (( ! JANUS_QUIET && ! JANUS_VERBOSE && ! JANUS_JSON_OUT && ! ${JANUS_NO_PROGRESS:-0} )) && [[ -t 2 ]]; then
        local mods=(); for entry in "${sel[@]}"; do mods+=("${entry%%$'\t'*}"); done
        ui_cursor_hide
        _scan_progress "$run_dir" "${mods[@]}" & prog_pid=$!
    fi
    pool_init "$JANUS_MOD_PARALLEL"
    for entry in "${sel[@]}"; do
        IFS=$'\t' read -r m mt mv <<<"$entry"
        pool_run _module_exec "$m" "$mt" "$mv" "$run_dir/$m"
    done
    # pool_wait espera a todos los hijos: la barra se para antes por su cuenta
    while (( $(jobs -rp | grep -vc "^${prog_pid:-x}$") > 0 )); do sleep 0.2; done
    if [[ -n "$prog_pid" ]]; then
        kill "$prog_pid" 2>/dev/null; wait "$prog_pid" 2>/dev/null
        ui_cursor_show
        { flock 8; ui_bar_clear; } 8>"$JANUS_TMP/.console.lock"
    fi

    _scan_summary "$run_dir" $(( SECONDS - t0 ))
    JANUS_LAST_RUN="$run_dir"
    (( JANUS_QUIET || JANUS_JSON_OUT )) || card_show "$run_dir"
}

# Ficha de resultados (py/janus_py/person_card.py) con la paleta de la interfaz
card_show() {
    ui_refresh_width          # el ancho de ahora (la ventana puede haber cambiado durante la búsqueda)
    C_RST="$C_RST" C_BOLD="$C_BOLD" C_DIM="$C_DIM" C_CYN="$C_CYN" C_BLU="$C_BLU" C_VIO="$C_VIO" C_MAG="$C_MAG" \
        C_GRN="$C_GRN" C_YEL="$C_YEL" C_RED="$C_RED" C_ORG="$C_ORG" C_WHT="$C_WHT" C_GRY="$C_GRY" C_TEA="$C_TEA" \
        C_PNK="$C_PNK" B_GRN="$B_GRN" B_RED="$B_RED" B_YEL="$B_YEL" B_CYN="$B_CYN" B_VIO="$B_VIO" B_GRY="$B_GRY" \
        K_INK="$K_INK" UI_BOX_W="${UI_BOX_W:-74}" PYTHONIOENCODING=utf-8 \
        py_run person_card "$1" "${2:-1}"
}

# Barra de progreso de la búsqueda (proceso aparte; se redibuja cada 0,2 s)
#  - Módulos terminados = status.json escritos
#  - Los módulos largos publican su avance en $JANUS_MOD_OUT/.progress:
#      "hechos total texto"   (p.ej. "310 760 sitios")   o   "- - texto" (fase sin contador)
# Peso de cada módulo en la barra (lo que tarda en proporción)
declare -A MOD_WEIGHT=([username_check]=30 [email_accounts]=3 [github_recon]=2 [leaks]=2)
_scan_progress() {
    local run_dir="$1"; shift
    local mods=("$@") total=${#@} w=28 t0=$SECONDS i=0
    local done_n part cur tot txt detail f bar fill pct k lab m wsum=0 wdone pw
    for m in "${mods[@]}"; do (( wsum += ${MOD_WEIGHT[$m]:-1} )); done
    trap 'exit 0' TERM
    while :; do
        done_n=0; wdone=0; part=0; pw=0; detail=""
        for m in "${mods[@]}"; do
            [[ -f "$run_dir/$m/status.json" ]] && { (( done_n++ )); (( wdone += ${MOD_WEIGHT[$m]:-1} )); }
        done
        # Avance parcial del módulo largo que siga en marcha
        for f in "$run_dir"/*/.progress; do
            [[ -f "$f" && ! -f "${f%/.progress}/status.json" ]] || continue
            read -r cur tot txt <"$f" 2>/dev/null || continue
            m="$(basename "${f%/.progress}")"; lab="${MOD_DESC_SHORT[$m]:-$m}"; pw=${MOD_WEIGHT[$m]:-1}
            if [[ "$cur" == P && "$tot" =~ ^[0-9]+$ ]]; then
                part=$(( tot > 100 ? 100 : tot )); detail="$lab: $txt"   # el módulo da su % exacto por fases
            elif [[ "$cur" =~ ^[0-9]+$ && "$tot" =~ ^[0-9]+$ && "$tot" -gt 0 ]]; then
                (( cur > tot )) && cur=$tot
                part=$(( cur * 85 / tot ))              # el último 15 %: verificar y relacionar
                detail="$lab: $cur/$tot $txt"
            else
                part=88; detail="$lab: $txt"
            fi
        done
        pct=$(( (wdone * 100 + part * pw) / wsum )); (( pct > 99 )) && pct=99
        [[ -n "$detail" ]] || detail="$done_n/$total módulos"
        # Barra fina con el degradado del banner; solo el tiempo restante (lo da cada fase)
        (( $(ui_cols) < 72 )) && detail="${detail#*: }"     # ventana estrecha: sin el nombre del módulo
        { flock 8; ui_bar_line "$(ui_spin_frame "$i")" "$pct" "$detail"; } 8>"$JANUS_TMP/.console.lock"
        (( i++ ))
        sleep 0.2
    done
}

_scan_summary() {
    local run_dir="$1" elapsed="$2" s rows=() total=0 m rc nf dur st
    for s in "$run_dir"/*/status.json; do
        [[ -f "$s" ]] || continue
        read -r m rc nf dur < <(jq -r '"\(.module) \(.rc) \(.findings) \(.duration)"' "$s")
        case "$rc" in
            0) st="${C_GRN}✔ ok${C_RST}" ;; 2) st="${C_YEL}○ omitido${C_RST}" ;;
            124|137) st="${C_RED}⏱ timeout${C_RST}" ;; *) st="${C_RED}✖ error${C_RST}" ;;
        esac
        rows+=("$m|$st|$nf|${dur}s"); (( total += nf ))
    done
    if (( JANUS_VERBOSE )); then
        ui_section "Resumen"
        ui_table "MÓDULO|ESTADO|HALLAZGOS|TIEMPO" "${rows[@]}"
        ui_kv "Hallazgos totales" "$total"
        ui_kv "Duración" "${elapsed}s"
        ui_kv "Datos crudos" "$run_dir"
    fi
    jq -s --arg id "$(basename "$run_dir")" --argjson el "$elapsed" \
        '{run:$id, elapsed:$el, modules:.}' "$run_dir"/*/status.json >"$run_dir/summary.json" 2>/dev/null
}
