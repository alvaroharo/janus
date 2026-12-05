#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/jobs.sh
#  Trabajos en paralelo que no se quedan colgados + tiempo restante para la barra.
# =============================================================================
[[ -n "${_JANUS_JOBS_LOADED:-}" ]] && return 0
_JANUS_JOBS_LOADED=1

# Corta un proceso y todos sus descendientes (curl, sleep…) para que no queden huérfanos
_kill_tree() {
    local p="$1" sig="${2:-TERM}" c
    if have pgrep; then for c in $(pgrep -P "$p" 2>/dev/null); do _kill_tree "$c" "$sig"; done; fi
    kill "-$sig" "$p" 2>/dev/null
}

# pool_wait_stall SEGUNDOS PATRÓN...: espera a los trabajos del pool, pero si en SEGUNDOS no
# termina ninguno más (contando ficheros PATRÓN), corta los que queden y sigue.
# Devuelve en STALL_KILLED cuántos se cortaron.
pool_wait_stall() {
    local lim="$1"; shift
    local pats=("$@") last=-1 n p t=$SECONDS left
    STALL_KILLED=0
    while left="$(jobs -rp | wc -l)"; (( left > 0 )); do
        n=0; for p in "${pats[@]}"; do n=$(( n + $(compgen -G "$p" | wc -l) )); done
        if (( n != last )); then last=$n; t=$SECONDS
        elif (( SECONDS - t >= lim )); then
            STALL_KILLED=$left
            log_file "pool_wait_stall: $left trabajos sin terminar en ${lim}s: se cortan"
            for p in $(jobs -rp); do _kill_tree "$p"; done
            sleep 1; for p in $(jobs -rp); do _kill_tree "$p" KILL; done
            break
        fi
        sleep 0.5
    done
    wait 2>/dev/null
    return 0
}

# Tiempo restante estimado: _eta hechos total segundos
_eta() {
    local d="$1" t="$2" s="$3" r
    (( d > 0 && s > 2 )) || { printf 'calculando…'; return; }
    r=$(( (t - d) * s / d ))
    if (( r >= 3600 )); then printf 'quedan ~%dh %02dm' $(( r / 3600 )) $(( r % 3600 / 60 ))
    elif (( r >= 60 )); then printf 'quedan ~%dm' $(( (r + 30) / 60 ))
    else printf 'quedan ~%ds' "$r"; fi
}
