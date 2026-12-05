#!/usr/bin/env bash
# @name      dorks
# @category  person
# @targets   email,username,phone
# @desc      Búsquedas listas para Google/Bing/DuckDuckGo (menciones, redes, anuncios, spam…); con Google CSE las ejecuta
# @deps      jq
# @keys_opt  GOOGLE_API_KEY GOOGLE_CSE_ID
# @mode      passive
# @timeout   300
# @version   2.0

# Formatos habituales de un teléfono, unidos con OR (los anuncios y webs los escriben de muchas formas)
_phone_formats() {
    local info f=()
    info="$(py_run phone_info "$1" "${JANUS_PHONE_REGION:-ES}" 2>/dev/null)"
    if json_ok "$info" && [[ -n "$(jget "$info" .e164)" ]]; then
        local n; n="$(jget "$info" .national_digits)"
        f+=("$(jget "$info" .international)" "$(jget "$info" .national)" "$(jget "$info" .e164)" "$n")
        # 600 12 34 56 (formato frecuente en España)
        (( ${#n} == 9 )) && f+=("${n:0:3} ${n:3:2} ${n:5:2} ${n:7:2}")
    else
        f+=("$1" "${1#+}")
    fi
    printf '%s\n' "${f[@]}" | awk 'NF && !s[$0]++' | sed 's/.*/"&"/' | paste -sd'|' | sed 's/|/ OR /g'
}

run() {
    local t="$JANUS_TARGET" ty="$JANUS_TARGET_TYPE" u="" fmts=""
    [[ "$ty" == email ]] && u="${t%@*}"
    [[ "$ty" == phone ]] && fmts="$(_phone_formats "$t")"
    local out="$JANUS_MOD_OUT/dorks.tsv" kind cat tpl q
    : >"$out"
    while IFS=$'\t' read -r kind cat tpl; do
        [[ -z "$kind" || "$kind" == \#* || "$kind" != "$ty" ]] && continue
        q="${tpl//\{\}/$t}"; q="${q//\{u\}/$u}"; q="${q//\{f\}/$fmts}"
        printf '%s\t%s\thttps://www.google.com/search?q=%s\thttps://www.bing.com/search?q=%s\thttps://duckduckgo.com/?q=%s\n' \
            "$cat" "$q" "$(urlencode "$q")" "$(urlencode "$q")" "$(urlencode "$q")" >>"$out"
    done <"$JANUS_SHARE/dorks.tsv"
    local n; n="$(grep -c . "$out")"
    ui_kv "Dorks generados" "$n"

    if apikey_has GOOGLE_API_KEY && apikey_has GOOGLE_CSE_ID; then
        local k cx; k="$(apikey GOOGLE_API_KEY)"; cx="$(apikey GOOGLE_CSE_ID)"
        while IFS=$'\t' read -r c q _; do
            http_json "https://www.googleapis.com/customsearch/v1?key=$k&cx=$cx&num=10&q=$(urlencode "$q")"
            local b="$HTTP_BODY"
            if [[ "$HTTP_CODE" != 2* ]] || [[ -n "$(jget "$b" .error.message)" ]]; then
                unverified "Google" "$(jget "$b" .error.message || true)$( [[ -z "$(jget "$b" .error.message)" ]] && http_reason "$HTTP_CODE")"
                break
            fi
            checked Google
            jq -c --arg c "$c" --arg q "$q" '.items[]? | {type:"url", value:.link, data:{tag:("dork_" + $c), title, snippet:(.snippet // "" | .[0:200]), query:$q, source:"Google"}}' <<<"$b"
        done <"$out" | emit_stream
    fi
    emit note "$n búsquedas preparadas" "$(jq -nc --arg f "$out" --argjson n "$n" '{tag:"dorks", file:$f, count:$n}')"
    return 0
}
