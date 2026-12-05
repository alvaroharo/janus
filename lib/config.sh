#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/config.sh
#  Carga segura de configuración (sin "source" ni eval) y gestión de API keys.
# =============================================================================
[[ -n "${_JANUS_CONFIG_LOADED:-}" ]] && return 0
_JANUS_CONFIG_LOADED=1

declare -gA APIKEYS=()

# Opciones de janus.conf que se permiten (lista blanca)
readonly CONFIG_ALLOWED="JANUS_THREADS JANUS_TIMEOUT JANUS_RETRIES JANUS_RATE_DELAY \
JANUS_CACHE_TTL JANUS_USE_CACHE JANUS_PROXY JANUS_USE_TOR JANUS_TOR_PROXY JANUS_UA_MODE \
JANUS_UA_FIXED JANUS_COLOR JANUS_LOG_LEVEL JANUS_DEFAULT_CASE JANUS_REPORT_FORMAT \
JANUS_DNS_MODE JANUS_DNS_RESOLVER JANUS_DOH_URL JANUS_MAX_SHOW JANUS_CRAWL_MAX JANUS_SUB_WORDLIST \
JANUS_MOD_PARALLEL JANUS_MOD_TIMEOUT_DEFAULT JANUS_SUB_RESOLVE JANUS_OPEN_REPORTS JANUS_PHONE_REGION JANUS_USER_DEPTH JANUS_RECURSE JANUS_RECURSE_MAX JANUS_CONTROL_CHECK JANUS_PROFILE_META JANUS_CORRELATE JANUS_CFFI JANUS_LOG_DAYS"

readonly APIKEYS_CATALOG="$JANUS_SHARE/apikeys.catalog"

# Lee "CLAVE=valor" línea a línea. Ignora comentarios y líneas vacías.
# Llama a la función callback con (clave, valor).
_config_parse_file() {
    local file="$1" cb="$2" line key val n=0
    [[ -r "$file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        (( n++ ))
        line="${line%$'\r'}"
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        if [[ "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
            # Quita comillas envolventes y espacios finales
            val="${val%"${val##*[![:space:]]}"}"
            if [[ "$val" =~ ^\"(.*)\"$ || "$val" =~ ^\'(.*)\'$ ]]; then val="${BASH_REMATCH[1]}"; fi
            "$cb" "$key" "$val"
        else
            log_file "Config: línea $n inválida en $file" WARN
        fi
    done <"$file"
}

_config_cb_main() {
    local k="$1" v="$2"
    if [[ " $CONFIG_ALLOWED " == *" $k "* ]]; then
        # Solo aplica si no lo ha fijado ya el entorno/CLI
        local envset="_CLI_SET_$k"
        [[ -n "${!envset:-}" ]] && return 0
        printf -v "$k" '%s' "$v"
    else
        log_file "Config: opción desconocida '$k' ignorada" WARN
    fi
}

_config_cb_keys() { [[ -n "$2" ]] && APIKEYS["$1"]="$2"; return 0; }

config_bootstrap() {
    if [[ ! -f "$JANUS_CONF_FILE" ]]; then
        cp "$JANUS_ROOT/config/janus.conf.example" "$JANUS_CONF_FILE" 2>/dev/null || : >"$JANUS_CONF_FILE"
    fi
    if [[ ! -f "$JANUS_KEYS_FILE" ]]; then
        cp "$JANUS_ROOT/config/apikeys.conf.example" "$JANUS_KEYS_FILE" 2>/dev/null || : >"$JANUS_KEYS_FILE"
    fi
    chmod 600 "$JANUS_KEYS_FILE" 2>/dev/null || true
}

config_load() {
    config_bootstrap
    _config_parse_file "$JANUS_CONF_FILE" _config_cb_main
    # Permisos del fichero de claves
    local perm
    perm="$(stat -c '%a' "$JANUS_KEYS_FILE" 2>/dev/null || echo 600)"
    if [[ "$perm" != "600" && "$perm" != "400" ]]; then
        log_warn "El fichero de API keys tiene permisos $perm. Corrigiendo a 600."
        chmod 600 "$JANUS_KEYS_FILE" 2>/dev/null || true
    fi
    config_load_keys
}

# Solo API keys (lo usa runner.sh: el resto de opciones llega por entorno)
config_load_keys() {
    _config_parse_file "$JANUS_KEYS_FILE" _config_cb_keys
    # Las variables de entorno tienen prioridad (útil en CI o contenedores)
    local name
    while IFS='|' read -r name _; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        [[ -n "${!name:-}" ]] && APIKEYS["$name"]="${!name}"
    done <"$APIKEYS_CATALOG" 2>/dev/null
    return 0
}

# Devuelve la key o vacío. Uso: key="$(apikey SHODAN_API_KEY)" || ...
apikey() {
    local v="${APIKEYS[$1]:-}"
    [[ -n "$v" ]] || return 1
    printf '%s' "$v"
}
apikey_has() { [[ -n "${APIKEYS[$1]:-}" ]]; }

_mask() { local s="$1"; (( ${#s} <= 8 )) && { printf '****'; return; }; printf '%s…%s' "${s:0:4}" "${s: -4}"; }

# Escribe/actualiza una clave en un fichero KEY=VALUE de forma atómica
_config_write_kv() {
    local file="$1" key="$2" val="$3" tmp
    tmp="$(mktemp "$file.XXXX")" || return 1
    chmod 600 "$tmp"
    if [[ -f "$file" ]] && grep -qE "^[[:space:]]*#?[[:space:]]*$key[[:space:]]*=" "$file"; then
        awk -v k="$key" -v v="$val" '
            BEGIN{done=0}
            $0 ~ "^[[:space:]]*#?[[:space:]]*"k"[[:space:]]*=" { if(!done){print k"=\""v"\""; done=1}; next }
            {print}' "$file" >"$tmp"
    else
        { [[ -f "$file" ]] && cat "$file"; printf '%s="%s"\n' "$key" "$val"; } >"$tmp"
    fi
    mv -f "$tmp" "$file"
}

config_set_key() {
    local key="${1^^}" val="$2"
    [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || { log_error "Nombre de clave inválido: $1"; return 1; }
    [[ "$val" == *'"'* || "$val" == *$'\n'* ]] && { log_error "La clave contiene caracteres no válidos"; return 1; }
    if ! grep -q "^$key|" "$APIKEYS_CATALOG" 2>/dev/null; then
        log_warn "$key no está en el catálogo de servicios conocidos (se guarda igualmente)"
    fi
    _config_write_kv "$JANUS_KEYS_FILE" "$key" "$val" && APIKEYS["$key"]="$val" \
        && log_ok "API key $key guardada ($(_mask "$val"))"
}

config_unset_key() {
    local key="${1^^}"
    [[ -f "$JANUS_KEYS_FILE" ]] || return 0
    sed -i -E "/^[[:space:]]*$key[[:space:]]*=/d" "$JANUS_KEYS_FILE"
    unset 'APIKEYS[$key]'
    log_ok "API key $key eliminada"
}

config_set_option() {
    local key="${1^^}" val="$2"
    [[ "$key" == JANUS_* ]] || key="JANUS_$key"
    [[ " $CONFIG_ALLOWED " == *" $key "* ]] || { log_error "Opción no permitida: $key"; log_info "Permitidas: $CONFIG_ALLOWED"; return 1; }
    _config_write_kv "$JANUS_CONF_FILE" "$key" "$val" && printf -v "$key" '%s' "$val" \
        && log_ok "$key = $val"
}

config_show() {
    ui_section "Configuración"
    ui_kv "Fichero config"   "$JANUS_CONF_FILE"
    ui_kv "Fichero API keys" "$JANUS_KEYS_FILE"
    ui_kv "Datos / casos"    "$JANUS_CASES_DIR"
    ui_kv "Caché"            "$JANUS_CACHE_DIR"
    ui_kv "Hilos"            "$JANUS_THREADS"
    ui_kv "Timeout"          "${JANUS_TIMEOUT}s  (reintentos: $JANUS_RETRIES)"
    ui_kv "Delay por host"   "${JANUS_RATE_DELAY}s"
    ui_kv "Caché HTTP"       "$( (( JANUS_USE_CACHE )) && echo "sí (TTL ${JANUS_CACHE_TTL}s)" || echo no)"
    ui_kv "Proxy"            "${JANUS_PROXY:-ninguno}"
    ui_kv "Tor"              "$( (( JANUS_USE_TOR )) && echo "sí ($JANUS_TOR_PROXY)" || echo no)"
    ui_kv "User-Agent"       "$JANUS_UA_MODE"
    ui_kv "Región teléfonos"  "${JANUS_PHONE_REGION:-ES}"
    ui_kv "Búsqueda usuarios" "${JANUS_USER_DEPTH:-normal}"
    ui_kv "DNS"              "$JANUS_DNS_MODE (efectivo: $(_dns_effective_mode))${JANUS_DNS_RESOLVER:+ @$JANUS_DNS_RESOLVER}"
    ui_kv "Plataforma"       "$JANUS_PLATFORM · $JANUS_DISTRO"
    config_list_keys
}

config_list_keys() {
    ui_section "API keys"
    local rows=() name svc url mods status
    while IFS='|' read -r name svc url mods; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        if apikey_has "$name"; then
            status="${C_GRN}✔ $(_mask "${APIKEYS[$name]}")${C_RST}"
        else
            status="${C_GRY}—${C_RST}"
        fi
        rows+=("$name|$svc|$status")
    done <"$APIKEYS_CATALOG"
    ui_table "CLAVE|SERVICIO|ESTADO" "${rows[@]}"
    printf '\n  %sAñadir:%s janus config set-key NOMBRE VALOR   %s(o: janus config keys-info)%s\n' \
        "$C_BOLD" "$C_RST" "$C_GRY" "$C_RST" >&2
}

config_keys_info() {
    ui_section "Dónde conseguir cada API key"
    local name svc url mods
    while IFS='|' read -r name svc url mods; do
        [[ -z "$name" || "$name" == \#* ]] && continue
        printf '  %s%-26s%s %s\n      %s%s%s  ->  módulos: %s\n' "$C_CYN" "$name" "$C_RST" "$svc" \
            "$C_UL" "$url" "$C_RST" "$mods" >&2
    done <"$APIKEYS_CATALOG"
}

# --- Estado persistente (caso activo, etc.)
state_get() { [[ -f "$JANUS_STATE_FILE" ]] && sed -n "s/^$1=//p" "$JANUS_STATE_FILE" | tail -1; }
state_set() {
    local k="$1" v="$2"
    touch "$JANUS_STATE_FILE"
    sed -i "/^$k=/d" "$JANUS_STATE_FILE"
    printf '%s=%s\n' "$k" "$v" >>"$JANUS_STATE_FILE"
}
