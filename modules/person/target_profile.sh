#!/usr/bin/env bash
# @name      target_profile
# @category  person
# @targets   email,phone,username
# @desc      Normaliza el objetivo y deriva alias (p.ej. el usuario de un email)
# @deps      python3
# @mode      passive
# @timeout   30
# @version   1.0
# =============================================================================
#  No hace peticiones de red. Clasifica el objetivo y genera pivotes que otros
#  módulos (y la correlación de la fase 6) pueden aprovechar.
# =============================================================================

run() {
    local t="$JANUS_TARGET" ty="$JANUS_TARGET_TYPE"
    ui_kv "Tipo" "$ty"
    ui_kv "Valor" "$t"

    case "$ty" in
        email)
            local user="${t%@*}" dom; dom="$(domain_from_email "$t")"
            emit email "$t" "$(jq -nc --arg u "$user" --arg d "$dom" '{local_part:$u, domain:$d}')"
            # La parte local suele reutilizarse como nombre de usuario en otras plataformas
            if [[ "$user" =~ ^[A-Za-z0-9._-]{3,30}$ ]]; then
                emit username "$user" '{"pivot":"parte local del email","confidence":"low"}'
            fi ;;
        phone)    emit phone "$t" '{"source":"entrada"}' ;;
        username) emit username "$t" '{"source":"entrada"}' ;;
    esac
    return 0
}
