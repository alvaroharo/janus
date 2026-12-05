#!/usr/bin/env bash
# @name      leaks
# @category  person
# @targets   email,phone,username
# @desc      Filtraciones de datos: Have I Been Pwned, LeakCheck e Intelligence X. Nunca guarda contraseñas
# @deps      jq
# @keys_opt  HIBP_API_KEY LEAKCHECK_API_KEY INTELX_API_KEY
# @mode      passive
# @timeout   180
# @version   2.0
# =============================================================================
#  Sin claves: LeakCheck público (email y usuario).
#  Con claves: HIBP (email, brechas y pastes), LeakCheck v2 (email, usuario,
#  teléfono) e IntelX (cualquier término).
#  De cada filtración solo se guarda el nombre, la fecha y qué TIPOS de datos se
#  expusieron; contraseñas y hashes se descartan siempre.
# =============================================================================

_hibp() {
    local e="$1" code ua="Janus-OSINT/$JANUS_VERSION" tmp="$JANUS_TMP/hibp.json"
    code="$(http_fetch GET "https://haveibeenpwned.com/api/v3/breachedaccount/$(urlencode "$e")?truncateResponse=false" "$tmp" \
        -H "hibp-api-key: $(apikey HIBP_API_KEY)" -H "user-agent: $ua")"
    case "$code" in
        200) checked HIBP
             jq -c '.[] | {type:"breach", value:.Name, data:{title:.Title, domain:.Domain, breach_date:.BreachDate, pwn_count:.PwnCount,
               data_classes:.DataClasses, verified:.IsVerified, source:"HIBP"}}' "$tmp" | emit_stream ;;
        404) checked HIBP; ui_debug "HIBP: no aparece" ;;
        *)   unverified HIBP "$(http_reason "$code")"; return 0 ;;
    esac
    code="$(http_fetch GET "https://haveibeenpwned.com/api/v3/pasteaccount/$(urlencode "$e")" "$tmp" \
        -H "hibp-api-key: $(apikey HIBP_API_KEY)" -H "user-agent: $ua")"
    case "$code" in
        200) jq -c '.[] | {type:"note", value:("Paste en " + .Source + ": " + (.Title // .Id)),
                 data:{tag:"paste", source:.Source, id:.Id, date:.Date}}' "$tmp" | emit_stream ;;
        404) ;;
        *)   unverified "HIBP pastes" "$(http_reason "$code")" ;;
    esac
}

_leakcheck() {
    local q="$1" kind="$2" b err
    if apikey_has LEAKCHECK_API_KEY; then
        http_json "https://leakcheck.io/api/v2/query/$(urlencode "$q")?type=$kind" -H "X-API-Key: $(apikey LEAKCHECK_API_KEY)"
        b="$HTTP_BODY"
        # v2: 404 / "Not found" = no aparece; cualquier otro fallo = no se pudo comprobar
        if [[ "$HTTP_CODE" == 404 ]] || [[ "$(jget "$b" .error)" =~ [Nn]ot\ found ]]; then checked LeakCheck; return 0; fi
        [[ "$HTTP_CODE" == 2* ]] && json_ok "$b" || { unverified LeakCheck "$(http_reason "$HTTP_CODE")"; return 0; }
        if [[ "$(jget "$b" .success)" == false ]]; then unverified LeakCheck "$(jget "$b" .error)"; return 0; fi
        checked LeakCheck
        jq -c '.result[]? | {type:"breach", value:(.source.name // "desconocida"), data:{breach_date:.source.breach_date,
            exposed_fields:([.fields[]?] | map(select(. != "password" and . != "hash"))),
            password_exposed:((.fields // []) | index("password") != null), source:"LeakCheck"}}' <<<"$b" | emit_stream
    elif [[ "$kind" != phone ]]; then
        http_json "https://leakcheck.io/api/public?check=$(urlencode "$q")"
        b="$HTTP_BODY"
        if [[ "$HTTP_CODE" != 2* ]] || ! json_ok "$b"; then unverified LeakCheck "$(http_reason "$HTTP_CODE")"; return 0; fi
        if [[ "$(jget "$b" .success)" != true ]]; then
            err="$(jget "$b" .error)"
            # La API pública responde success:false tanto si no hay nada como si falla
            if [[ "$err" =~ [Nn]ot\ found ]]; then checked LeakCheck; else unverified LeakCheck "${err:-respuesta sin datos}"; fi
            return 0
        fi
        checked LeakCheck
        jq -c --argjson f "$(jq -c '(.fields // []) | map(select(. != "password" and . != "hash"))' <<<"$b")" \
            --argjson pw "$(jq '(.fields // []) | index("password") != null' <<<"$b")" \
            '.sources[]? | {type:"breach", value:.name, data:{breach_date:.date, exposed_fields:$f, password_exposed:$pw, source:"LeakCheck"}}' <<<"$b" \
            | emit_stream
    fi
}

_intelx() {
    local term="$1" key base id b code
    key="$(apikey INTELX_API_KEY)"; base="${JANUS_INTELX_URL:-https://free.intelx.io}"
    code="$(http_fetch POST "$base/intelligent/search" "$JANUS_TMP/ix.json" \
        --data-raw "$(jq -nc --arg t "$term" '{term:$t, maxresults:50, media:0, sort:2, timeout:5, terminate:[]}')" \
        -H "x-key: $key" -H 'Content-Type: application/json')"
    id="$(jq -r '.id // empty' "$JANUS_TMP/ix.json" 2>/dev/null)"
    [[ -z "$id" ]] && { unverified IntelX "$(http_reason "$code")"; return 0; }
    sleep 3
    JANUS_USE_CACHE=0 http_json "$base/intelligent/search/result?id=$id&limit=50" -H "x-key: $key"
    b="$HTTP_BODY"
    if [[ "$HTTP_CODE" != 2* ]] || ! json_ok "$b"; then unverified IntelX "$(http_reason "$HTTP_CODE")"; return 0; fi
    checked IntelX
    jq -c '.records[]? | {type:"credential_leak", value:(.name // .systemid), data:{tag:"intelx", bucket, date, source:"IntelX"}}' <<<"$b" | emit_stream
}

run() {
    local t="$JANUS_TARGET" ty="$JANUS_TARGET_TYPE"
    if [[ "$ty" == phone ]]; then
        # Las bases de filtraciones guardan el número sin '+'
        t="${t#+}"
        apikey_has LEAKCHECK_API_KEY || apikey_has INTELX_API_KEY \
            || skip "para teléfonos necesita LEAKCHECK_API_KEY o INTELX_API_KEY"
    fi
    [[ "$ty" == email ]] && apikey_has HIBP_API_KEY && _hibp "$t"
    _leakcheck "$t" "$ty"
    apikey_has INTELX_API_KEY && _intelx "$t"
    local nb; nb="$(grep -c '"type":"breach"' "$JANUS_MOD_OUT/findings.jsonl" 2>/dev/null || echo 0)"
    ui_kv "Filtraciones" "$nb"
    return 0
}
