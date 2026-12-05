#!/usr/bin/env bash
# @name      github_recon
# @category  person
# @targets   username,email
# @desc      GitHub: perfil, organizaciones, repos, emails de commits públicos y claves SSH/GPG
# @deps      jq
# @keys_opt  GITHUB_TOKEN
# @mode      passive
# @timeout   300
# @version   1.0
# =============================================================================
#  Sin token: 60 peticiones/hora. Con GITHUB_TOKEN: 5000/hora y búsqueda por email.
# =============================================================================

_gh_h() { GH_H=(-H 'Accept: application/vnd.github+json'); apikey_has GITHUB_TOKEN && GH_H+=(-H "Authorization: Bearer $(apikey GITHUB_TOKEN)"); return 0; }
GH()  { local GH_H; _gh_h; http_get "https://api.github.com$1" "${GH_H[@]}"; }
# GHJ RUTA: como GH pero sin subshell (HTTP_CODE / HTTP_BODY)
GHJ() { local GH_H; _gh_h; http_json "https://api.github.com$1" "${GH_H[@]}"; }
# Motivo de un fallo de la API de GitHub (sin token el límite es de 60 peticiones/hora)
_gh_reason() {
    if [[ "$HTTP_CODE" =~ ^(403|429)$ ]] && [[ "$HTTP_BODY" == *"rate limit"* ]]; then
        apikey_has GITHUB_TOKEN && echo "límite de la API" || echo "límite de la API (60/hora sin GITHUB_TOKEN)"
    else http_reason "$HTTP_CODE"; fi
}

_user() {
    local u="$1" b
    GHJ "/users/$u"; b="$HTTP_BODY"
    if [[ "$HTTP_CODE" == 404 ]]; then checked GitHub; ui_info "No existe el usuario GitHub $u"; return 1; fi
    if [[ "$HTTP_CODE" != 2* ]] || [[ -z "$(jget "$b" .login)" ]]; then unverified GitHub "$(_gh_reason)"; return 1; fi
    checked GitHub
    printf '%s' "$b" | save_raw "user_$u.json"
    local name company loc blog mail bio tw created repos followers type
    name="$(jget "$b" .name)"; company="$(jget "$b" .company)"; loc="$(jget "$b" .location)"; blog="$(jget "$b" .blog)"
    mail="$(jget "$b" .email)"; bio="$(jget "$b" .bio)"; tw="$(jget "$b" .twitter_username)"; created="$(jget "$b" .created_at)"
    repos="$(jget "$b" .public_repos)"; followers="$(jget "$b" .followers)"; type="$(jget "$b" .type)"
    ui_kv "Perfil" "https://github.com/$u ($type)"
    [[ -n "$name" ]] && ui_kv "Nombre" "$name"
    [[ -n "$company" ]] && ui_kv "Empresa" "$company"
    [[ -n "$loc" ]] && ui_kv "Ubicación" "$loc"
    ui_kv "Repos / seguidores" "$repos / $followers  (desde ${created:0:10})"
    emit social_profile "https://github.com/$u" "$(jq -c '{network:"GitHub", login, name, company, location, blog, bio, created_at, public_repos, followers, type, source:"github"}' <<<"$b")"
    [[ -n "$name" && "$type" == User ]] && emit person "$name" "$(jq -nc --arg u "$u" '{github:$u, source:"github"}')"
    [[ -n "$company" ]] && emit organization "${company#@}" '{"source":"github_profile"}'
    [[ -n "$loc" ]] && emit location "$loc" "$(jq -nc --arg u "$u" '{github:$u, source:"github"}')"
    [[ -n "$blog" ]] && emit url "$blog" '{"source":"github_profile"}'
    [[ -n "$mail" ]] && emit email "${mail,,}" '{"source":"github_profile"}'
    [[ -n "$tw" ]] && emit social_profile "https://x.com/$tw" '{"network":"X/Twitter","source":"github"}'

    # Organizaciones
    GH "/users/$u/orgs" | jq -c '.[]? | {type:"organization", value:.login, data:{github_org:("https://github.com/" + .login), source:"github"}}' | emit_stream
    # Repos propios (no forks), lenguajes
    GH "/users/$u/repos?per_page=100&sort=updated" >"$JANUS_TMP/repos.json"
    jq -c '.[]? | select(.fork==false) | {type:"url", value:.html_url, data:{tag:"repository", description, language, stars:.stargazers_count, updated:.pushed_at, source:"github"}}' \
        "$JANUS_TMP/repos.json" | JANUS_MAX_SHOW=10 emit_stream
    local langs; langs="$(jq -r '[.[]? | select(.fork==false) | .language // empty] | group_by(.) | map("\(.[0])(\(length))") | join(" ")' "$JANUS_TMP/repos.json")"
    [[ -n "$langs" ]] && ui_kv "Lenguajes" "$langs"

    # Emails de commits públicos (eventos Push) — ignora los noreply
    GH "/users/$u/events/public?per_page=100" | jq -r '.[]? | select(.type=="PushEvent") | .payload.commits[]? | "\(.author.email)\t\(.author.name)"' 2>/dev/null \
        | sort -u | grep -viE 'noreply|users\.noreply\.github\.com' >"$JANUS_TMP/commit_emails.tsv"
    # Si no hay eventos recientes, mira el último commit de los 5 repos más recientes
    if [[ ! -s "$JANUS_TMP/commit_emails.tsv" ]]; then
        local r
        for r in $(jq -r '[.[]? | select(.fork==false)] | .[0:5][] | .name' "$JANUS_TMP/repos.json"); do
            GH "/repos/$u/$r/commits?per_page=5&author=$u" | jq -r '.[]? | "\(.commit.author.email)\t\(.commit.author.name)"' 2>/dev/null
        done | sort -u | grep -viE 'noreply' >"$JANUS_TMP/commit_emails.tsv"
    fi
    [[ -s "$JANUS_TMP/commit_emails.tsv" ]] && ui_kv "Emails en commits" "$(wc -l <"$JANUS_TMP/commit_emails.tsv")"
    jq -Rc --arg u "$u" 'split("\t") | {type:"email", value:(.[0]|ascii_downcase), data:{commit_name:.[1], github:$u, source:"github_commits"}}' \
        "$JANUS_TMP/commit_emails.tsv" | emit_stream

    # Claves SSH y GPG públicas (huellas útiles para correlacionar identidades)
    local keys; keys="$(http_get "https://github.com/$u.keys" | grep -c '^ssh-')"
    (( ${keys:-0} > 0 )) && http_get "https://github.com/$u.keys" | grep '^ssh-' | while read -r kt kb _; do
        printf '%s' "$kb" | base64 -d 2>/dev/null | sha256sum | cut -c1-64 | jq -Rc --arg t "$kt" --arg u "$u" \
            '{type:"hash", value:., data:{kind:"ssh_key_sha256", key_type:$t, github:$u, source:"github"}}'
    done | emit_stream
    GH "/users/$u/gpg_keys" | jq -c '.[]? | {type:"hash", value:.key_id, data:{kind:"gpg_key_id", emails:[.emails[]?.email], source:"github"}}' | emit_stream
    GH "/users/$u/gpg_keys" | jq -r '.[]?.emails[]?.email' | sort -u | jq -Rc '{type:"email", value:ascii_downcase, data:{source:"github_gpg"}}' | emit_stream
    return 0
}

run() {
    case "$JANUS_TARGET_TYPE" in
        username) _user "$JANUS_TARGET" ;;
        email)
            apikey_has GITHUB_TOKEN || skip "buscar usuarios por email requiere GITHUB_TOKEN"
            GHJ "/search/users?q=$(urlencode "$JANUS_TARGET")+in:email"
            [[ "$HTTP_CODE" == 2* ]] || { unverified GitHub "$(_gh_reason)"; return 0; }
            checked GitHub
            local logins; logins="$(jq -r '.items[]?.login' <<<"$HTTP_BODY" 2>/dev/null)"
            [[ -z "$logins" ]] && { ui_info "Ningún usuario GitHub con ese email público"; return 0; }
            local l; for l in $logins; do _user "$l"; done ;;
    esac
    return 0
}
