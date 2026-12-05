#!/usr/bin/env bash
# @name      email_accounts
# @category  person
# @targets   email
# @desc      Servicios donde el email tiene cuenta registrada (holehe, 120+ sitios)
# @deps      holehe
# @mode      active
# @timeout   600
# @version   1.0
# =============================================================================
#  Wrapper de holehe (pip install holehe; janus deps python lo ofrece).
#  Se marca activo porque interactúa con formularios de registro/recuperación
#  de terceros (no con el objetivo), lo que puede generar avisos en algunos servicios.
# =============================================================================

run() {
    local e="$JANUS_TARGET" bin
    net_tool holehe || skip "holehe no disponible (o modo pruebas)"
    bin="$(dep_bin holehe)"
    # Nunca por conexión directa si pediste Tor o proxy: o va por ellos o no se ejecuta
    local wrap=() envp=()
    if (( JANUS_USE_TOR )); then
        have torsocks || skip "con --tor holehe necesita torsocks (sudo apt install torsocks); no se ejecuta para no exponer tu IP"
        wrap=(torsocks)
    elif [[ -n "$JANUS_PROXY" ]]; then
        # holehe usa httpx, que respeta las variables de proxy estándar
        envp=(HTTP_PROXY="$JANUS_PROXY" HTTPS_PROXY="$JANUS_PROXY" ALL_PROXY="$JANUS_PROXY" http_proxy="$JANUS_PROXY" https_proxy="$JANUS_PROXY" all_proxy="$JANUS_PROXY")
    fi
    local rc=0
    env "${envp[@]}" timeout 500 "${wrap[@]}" "$bin" "$e" --no-color --no-clear >"$JANUS_MOD_OUT/holehe.txt" 2>"$JANUS_MOD_OUT/holehe.err" || rc=$?
    local n nx nall
    n="$(grep -cE '^\[\+\] [a-z0-9.-]+\.[a-z]{2,}' "$JANUS_MOD_OUT/holehe.txt")"
    nx="$(grep -cE '^\[x\] [a-z0-9.-]+\.[a-z]{2,}' "$JANUS_MOD_OUT/holehe.txt")"
    nall="$(grep -cE '^\[[-+x]\] [a-z0-9.-]+\.[a-z]{2,}' "$JANUS_MOD_OUT/holehe.txt")"
    if (( nall == 0 )); then
        unverified holehe "$( (( rc == 124 )) && echo "tiempo agotado" || echo "no devolvió resultados (rc=$rc)")"
    else
        checked holehe
        (( nx > 0 )) && unverified holehe "$nx de $nall servicios no respondieron (límite de peticiones)"
    fi
    ui_kv "Cuentas encontradas" "$n"
    grep -E '^\[\+\] [a-z0-9.-]+\.[a-z]{2,}' "$JANUS_MOD_OUT/holehe.txt" | sed -E 's/^\[\+\] //; s/[[:space:]].*$//' | sort -u \
        | jq -Rc --arg e "$e" '{type:"social_profile", value:(. + " (" + $e + ")"), data:{service:., email:$e, tag:"registered_account", source:"holehe"}}' \
        | emit_stream
    # holehe a veces muestra emails/teléfonos de recuperación parcialmente ocultos
    grep -oE '[a-z0-9*]+\*+[a-z0-9*]*@[a-z0-9*.-]+|\+?[0-9*]{2,}\*{3,}[0-9]{2,}' "$JANUS_MOD_OUT/holehe.txt" | sort -u \
        | jq -Rc '{type:"note", value:("Dato de recuperación parcial: " + .), data:{tag:"recovery_hint", source:"holehe"}}' | emit_stream
    return 0
}
