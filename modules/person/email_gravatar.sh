#!/usr/bin/env bash
# @name      email_gravatar
# @category  person
# @targets   email
# @desc      Perfil público de Gravatar: nombre, ubicación, avatar, biografía y cuentas enlazadas
# @deps      jq
# @mode      passive
# @timeout   60
# @version   1.0

run() {
    local e="${JANUS_TARGET,,}" md5 sha b
    md5="$(printf '%s' "$e" | md5sum | cut -d' ' -f1)"
    sha="$(printf '%s' "$e" | sha256sum | cut -d' ' -f1)"

    local code; code="$(http_code "https://www.gravatar.com/avatar/$md5?d=404&s=80")"
    # 404 = no tiene Gravatar; cualquier otro fallo = no se sabe
    [[ "$code" == 200 || "$code" == 404 ]] || { unverified Gravatar "$(http_reason "$code")"; return 0; }
    checked Gravatar
    [[ "$code" == 200 ]] && { ui_kv "Avatar" "https://www.gravatar.com/avatar/$md5?s=400"; emit url "https://www.gravatar.com/avatar/$md5?s=400" '{"tag":"avatar","source":"gravatar"}'; }

    b="$(http_get "https://api.gravatar.com/v3/profiles/$sha")"
    if ! json_ok "$b" || [[ -z "$(jget "$b" .hash)" ]]; then
        b="$(http_get "https://en.gravatar.com/$md5.json" | jq -c '.entry[0] // empty' 2>/dev/null)"
    fi
    if ! json_ok "$b" || [[ "$b" == "" ]]; then
        [[ "$code" == 200 ]] || ui_info "Sin perfil Gravatar"
        return 0
    fi
    printf '%s' "$b" | save_raw gravatar.json
    local name loc about user url
    name="$(jq -r '.display_name // .displayName // empty' <<<"$b")"
    loc="$(jq -r '.location // .currentLocation // empty' <<<"$b")"
    about="$(jq -r '.description // .aboutMe // empty' <<<"$b" | head -c 200)"
    user="$(jq -r '.preferredUsername // (.profile_url // "" | split("/") | last) // empty' <<<"$b")"
    url="$(jq -r '.profile_url // .profileUrl // empty' <<<"$b")"
    [[ -n "$name" ]] && { ui_kv "Nombre" "$name"; emit person "$name" '{"source":"gravatar"}'; }
    [[ -n "$loc" ]] && { ui_kv "Ubicación" "$loc"; emit location "$loc" '{"source":"gravatar"}'; }
    [[ -n "$about" ]] && ui_kv "Bio" "$about"
    [[ -n "$user" ]] && emit username "$user" '{"source":"gravatar"}'
    [[ -n "$url" ]] && emit social_profile "$url" '{"network":"Gravatar"}'
    jq -c '(.verified_accounts // .accounts // [])[] | {type:"social_profile", value:(.url // .profile_url),
        data:{network:(.service_label // .shortname // .service_type), username:(.username // .display), source:"gravatar"}}' <<<"$b" 2>/dev/null \
        | emit_stream
    jq -c '(.links // .urls // [])[] | {type:"url", value:(.url // .value), data:{title:(.label // .title), source:"gravatar"}}' <<<"$b" 2>/dev/null | emit_stream
    return 0
}
