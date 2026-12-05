#!/usr/bin/env bash
# @name      mi_modulo
# @category  domain
# @targets   domain
# @desc      Descripción corta de lo que hace
# @deps      curl jq
# @keys
# @keys_opt
# @mode      passive
# @timeout   120
# @version   1.0
# =============================================================================
#  PLANTILLA DE MÓDULO JANUS
#  Copia este fichero a modules/<categoria>/<nombre>.sh y edita la cabecera.
#
#  Contexto disponible (variables de entorno):
#    JANUS_TARGET       objetivo ya normalizado (ej: example.com)
#    JANUS_TARGET_TYPE  tipo (domain, ip, email, url, username, phone, hash, file, asn, cidr)
#    JANUS_MOD_OUT      carpeta para guardar salidas crudas de este módulo
#    JANUS_THREADS      concurrencia sugerida
#    JANUS_ACTIVE       1 si el usuario permitió módulos activos
#
#  Helpers:
#    http_get URL [args curl]      cuerpo por stdout (caché, rate-limit, proxy/Tor, UA)
#    http_post URL DATA [args]     ídem POST
#    http_code URL                 solo código HTTP
#    emit TIPO VALOR [JSON]        registra un hallazgo (se guarda en el caso)
#    save_raw fichero              guarda stdin en $JANUS_MOD_OUT/fichero
#    need_key NOMBRE               omite el módulo si falta la API key
#    apikey NOMBRE                 devuelve la API key
#    skip "motivo" / fail "motivo" termina como omitido / error
#    pool_init N; pool_run fn args; pool_wait   paralelismo controlado
#    py_run modulo args            ejecuta un helper de py/janus_py
#    ui_kv / ui_info / ui_ok / ui_warn / log_debug   salida en pantalla
#
#  Tipos de hallazgo recomendados (para correlación posterior):
#    domain subdomain ip ipv6 email username phone url asn netblock
#    dns_record mx ns txt cert technology port service hash person
#    organization location social_profile breach credential_leak
#    file metadata vuln note
# =============================================================================

run() {
    ui_info "Analizando $JANUS_TARGET"

    local body
    body="$(http_get "https://api.ejemplo.com/lookup?q=$JANUS_TARGET")" || fail "la API no responde"
    printf '%s' "$body" | save_raw lookup.json

    local ip
    ip="$(jget "$body" '.ip')"
    [[ -n "$ip" ]] && emit ip "$ip" "$(jq -nc --arg s api.ejemplo.com '{source:$s}')"

    return 0
}
