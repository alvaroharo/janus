#!/usr/bin/env bash
# @name      phone_lookup
# @category  person
# @targets   phone
# @desc      Teléfono: validez, formatos, país, zona, operador original, tipo de línea, zona horaria y NumVerify
# @deps      python3 jq
# @keys_opt  NUMVERIFY_API_KEY
# @mode      passive
# @timeout   60
# @version   2.0
# =============================================================================
#  Los números sin prefijo (+34…) se interpretan con JANUS_PHONE_REGION (def. ES).
#  "Operador original" = al que se asignó el rango; con portabilidad puede haber cambiado.
# =============================================================================

run() {
    local p="$JANUS_TARGET" info
    info="$(py_run phone_info "$p" "${JANUS_PHONE_REGION:-ES}" 2>/dev/null)" || true
    json_ok "$info" || info='{}'
    [[ -n "$(jget "$info" .error)" ]] && fail "número no válido: $(jget "$info" .error)"
    if [[ -n "$(jget "$info" .note)" ]]; then
        ui_warn "$(jget "$info" .note)"
        emit phone "$(jget "$info" .e164_guess)" "$(jq -c '. + {source:"phone_lookup"}' <<<"$info")"
        _links "$(jget "$info" .e164_guess)"
        return 0
    fi
    local e164; e164="$(jget "$info" .e164)"
    ui_kv "Número" "$(jget "$info" .international)"
    ui_kv "Válido" "$(jget "$info" .valid)"
    ui_kv "País" "$(jget "$info" .country_name) ($(jget "$info" .region))"
    ui_kv "Tipo" "$(jget "$info" .line_type_es)"
    emit phone "$e164" "$(jq -c '. + {source:"phone_lookup"}' <<<"$info")"
    local loc; loc="$(jget "$info" .location)"
    [[ -n "$loc" && "$loc" != "$(jget "$info" .country_name)" ]] && emit location "$loc" "$(jq -nc --arg p "$e164" '{phone:$p, precision:"zona de numeración", source:"phonenumbers"}')"

    if apikey_has NUMVERIFY_API_KEY; then
        # https: la clave y el número no viajan en claro
        http_json "https://apilayer.net/api/validate?access_key=$(apikey NUMVERIFY_API_KEY)&number=${e164#+}"
        local b="$HTTP_BODY"
        if [[ "$HTTP_CODE" != 2* ]]; then
            unverified NumVerify "$(http_reason "$HTTP_CODE")"
        elif json_ok "$b" && [[ -n "$(jget "$b" .valid)" ]]; then
            checked NumVerify
            emit note "NumVerify: $(jget "$b" .carrier) · $(jget "$b" .line_type)" \
                "$(jq -c '{tag:"numverify", valid, carrier, line_type, location, country_name, source:"numverify"}' <<<"$b")"
        else
            unverified NumVerify "$(jget "$b" .error.info)"
        fi
    fi

    _links "$e164" "$(jget "$info" .region)" "$(jget "$info" .national)"
    return 0
}

# Enlaces para comprobar a mano (abren el chat / perfil si el número está registrado)
# _links E164 [REGIÓN] [NACIONAL]: enlaces para comprobar a mano (Janus no los consulta)
#   mensajería   ¿tiene cuenta? (WhatsApp, Telegram, Signal, Viber)
#   presencia    menciones públicas: Google con todos los formatos, negocios en Google Maps y
#                directorios de "quién llama" / spam del país
_links() {
    local e="+${1#+}" region="${2:-}" nat="${3:-}" d="${1#+}" natd cc
    # Sin phonenumbers: país y formato nacional a partir del prefijo (países con directorio)
    if [[ -z "$region" ]]; then
        for cc in 34:ES 49:DE 33:FR 39:IT 44:GB 43:AT 41:CH 31:NL; do
            [[ "$d" == "${cc%%:*}"* ]] && { region="${cc#*:}"; nat="${d#"${cc%%:*}"}"; break; }
        done
        # Prefijo troncal "0" en el formato nacional
        [[ "$region" =~ ^(DE|FR|GB|AT|CH|NL)$ && -n "$nat" ]] && nat="0$nat"
    fi
    natd="${nat//[^0-9]/}"
    # Búsqueda exacta corta (cabe entera en la ficha); el resto de formatos: janus dorks N
    local q="\"${natd:-$e}\""
    local tellows=""
    case "$region" in
        ES) tellows=es ;; DE) tellows=de ;; FR) tellows=fr ;; IT) tellows=it ;;
        GB) tellows=co.uk ;; AT) tellows=at ;; CH) tellows=ch ;; NL) tellows=nl ;;
    esac
    {
        jq -nc --arg d "$d" '
          {type:"url", value:("https://wa.me/" + $d), data:{tag:"phone_link", group:"mensajeria", service:"WhatsApp"}},
          {type:"url", value:("https://t.me/+" + $d), data:{tag:"phone_link", group:"mensajeria", service:"Telegram"}},
          {type:"url", value:("https://signal.me/#p/+" + $d), data:{tag:"phone_link", group:"mensajeria", service:"Signal"}},
          {type:"url", value:("viber://chat?number=%2B" + $d), data:{tag:"phone_link", group:"mensajeria", service:"Viber"}}'
        jq -nc --arg g "https://www.google.com/search?q=$(urlencode "$q")" --arg m "https://www.google.com/maps/search/$(urlencode "$e")" '
          {type:"url", value:$g, data:{tag:"phone_link", group:"presencia", service:"Google", note:"menciones exactas del número"}},
          {type:"url", value:$m, data:{tag:"phone_link", group:"presencia", service:"Google Maps", note:"negocios con ese número"}}'
        [[ -n "$tellows" && -n "$natd" ]] && jq -nc --arg u "https://www.tellows.$tellows/num/$natd" \
            '{type:"url", value:$u, data:{tag:"phone_link", group:"presencia", service:"Tellows", note:"opiniones y avisos de spam"}}'
        [[ "$region" == ES && -n "$natd" ]] && jq -nc --arg u "https://www.listaspam.com/busca.php?Telefono=$natd" \
            '{type:"url", value:$u, data:{tag:"phone_link", group:"presencia", service:"ListaSpam", note:"denuncias de llamadas"}}'
    } | JANUS_MAX_SHOW=0 emit_stream
}
