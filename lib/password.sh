#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/password.sh
#  ¿Está filtrada mi contraseña? Have I Been Pwned · Pwned Passwords (gratis, sin clave)
#
#  Privacidad (k-anonimato): la contraseña nunca sale del equipo. Se calcula su
#  SHA-1 en local, se envían solo los 5 primeros caracteres del hash y la
#  comparación con la lista que devuelve HIBP se hace aquí. La API recibe además
#  relleno aleatorio (Add-Padding) para que ni el tamaño de la respuesta delate nada.
#  Nunca se escribe en disco, ni en el historial, ni en los logs, ni en la caché.
# =============================================================================
[[ -n "${_JANUS_PASSWORD_LOADED:-}" ]] && return 0
_JANUS_PASSWORD_LOADED=1

readonly HIBP_RANGE_URL="https://api.pwnedpasswords.com/range"

# password_pwned_count CONTRASEÑA -> nº de veces que aparece (0 = no aparece). rc 2 = error de red
password_pwned_count() {
    local hash body count
    # printf es interno de bash: la contraseña no aparece en la lista de procesos
    hash="$(printf '%s' "$1" | sha1sum)"; hash="${hash%% *}"; hash="${hash^^}"
    body="$(JANUS_USE_CACHE=0 http_get "$HIBP_RANGE_URL/${hash:0:5}" -H "Add-Padding: true")" || return 2
    [[ -n "$body" ]] || return 2
    # Formato: SUFIJO:VECES por línea (las líneas de relleno llevan VECES=0)
    count="$(tr -d '\r' <<<"$body" | grep -m1 "^${hash:5}:" | cut -d: -f2)"
    printf '%s' "${count:-0}"
}

# Pistas de robustez calculadas en local (solo orientativas)
_password_hints() {
    local pw="$1" n=${#1} classes=0 hints=()
    [[ "$pw" =~ [a-z] ]] && (( classes++ ))
    [[ "$pw" =~ [A-Z] ]] && (( classes++ ))
    [[ "$pw" =~ [0-9] ]] && (( classes++ ))
    [[ "$pw" =~ [^a-zA-Z0-9] ]] && (( classes++ ))
    (( n < 12 )) && hints+=("Es corta ($n caracteres): mejor 12 o más, o una frase de varias palabras")
    (( classes < 3 && n < 16 )) && hints+=("Mezcla mayúsculas, minúsculas, números y símbolos")
    [[ "$pw" =~ ^[0-9]+$ ]] && hints+=("Solo números: se adivina en segundos")
    [[ "$pw" =~ (.)\1\1 ]] && hints+=("Tiene caracteres repetidos seguidos")
    [[ "${pw,,}" =~ (123|abc|qwerty|password|contrase|admin|1234) ]] && hints+=("Contiene una secuencia muy común")
    local h; for h in "${hints[@]}"; do ui_info "$h"; done
    (( ${#hints[@]} == 0 ))
}

# password_check CONTRASEÑA -> muestra el veredicto. rc 0 no filtrada · 1 filtrada · 2 error
password_check() {
    local pw="$1" count rc
    [[ -n "$pw" ]] || { ui_warn "No has escrito ninguna contraseña"; return 2; }
    ui_section "Comprobación de contraseña"
    count="$(password_pwned_count "$pw")"; rc=$?
    if (( rc != 0 )); then
        ui_err "No se pudo consultar Have I Been Pwned (¿sin conexión, Tor o proxy caídos?)"
        return 2
    fi
    if (( count > 0 )); then
        printf '\n   %s  %s\n\n' "$(ui_badge "$B_RED" "FILTRADA")" \
            "${C_BOLD}Aparece $(sed ':a;s/\B[0-9]\{3\}\>/.&/;ta' <<<"$count") veces en filtraciones públicas${C_RST}" >&2
        ui_warn "Cámbiala ya, y también en todos los sitios donde uses la misma o una parecida."
        ui_info "Los atacantes prueban estas contraseñas antes que ninguna otra (ataques de diccionario y credential stuffing)."
        ui_info "Usa un gestor de contraseñas y activa la verificación en dos pasos donde puedas."
        return 1
    fi
    printf '\n   %s  %s\n\n' "$(ui_badge "$B_GRN" "NO FILTRADA")" \
        "${C_BOLD}No aparece en ninguna filtración conocida por HIBP${C_RST}" >&2
    if _password_hints "$pw"; then
        ui_ok "Además tiene buena pinta: longitud y variedad de caracteres correctas."
    else
        ui_info "No estar filtrada no la hace segura: revisa las pistas de arriba."
    fi
    return 0
}

# Pide la contraseña sin eco (o la lee de stdin con --stdin) y la comprueba
password_interactive() {
    local from_stdin="${1:-0}" pw rc
    if (( from_stdin )) || ! { : >/dev/tty; } 2>/dev/null; then
        IFS= read -r pw || true
    else
        ui_info "Se envían solo 5 caracteres del hash SHA-1: tu contraseña no sale de este equipo ni se guarda."
        pw="$(ui_ask_secret "Contraseña")"
    fi
    password_check "$pw"; rc=$?
    pw=""; unset pw
    return $rc
}
