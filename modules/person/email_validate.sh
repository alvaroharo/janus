#!/usr/bin/env bash
# @name      email_validate
# @category  person
# @targets   email
# @desc      Validación de email: sintaxis, MX, desechable/relay, cuenta de rol, catch-all (DNS) y proveedor
# @deps      jq
# @mode      passive
# @timeout   60
# @version   1.0

ROLE_RE='^(admin|administrator|info|contact|contacto|sales|ventas|support|soporte|help|helpdesk|billing|facturacion|accounts|hr|rrhh|jobs|careers|empleo|marketing|press|prensa|media|noreply|no-reply|donotreply|postmaster|hostmaster|webmaster|abuse|security|privacy|legal|office|hello|hola|team|it|dpo|compliance|finance|newsletter|orders|pedidos|reception|recepcion)$'
RELAY_RE='^(duck\.com|mozmail\.com|relay\.firefox\.com|privaterelay\.appleid\.com|simplelogin\.(com|co|io)|anonaddy\.(me|com)|addy\.io|passmail\.(net|com))$'
FREE_RE='^(gmail|googlemail|hotmail|outlook|live|msn|yahoo|ymail|icloud|me|mac|aol|gmx|web|protonmail|proton|pm|zoho|yandex|mail|tutanota|tuta|fastmail|hey|orange|wanadoo|free|laposte|libero|virgilio|t-online|telefonica|movistar|terra|qq|163|126|naver)\.'

run() {
    local e="$JANUS_TARGET" user dom
    user="${e%@*}"; dom="$(domain_from_email "$e")"
    local tags=() valid=true

    # Sintaxis (RFC 5321 práctica)
    (( ${#user} > 64 || ${#e} > 254 )) && { valid=false; tags+=("longitud inválida"); }
    [[ "$user" == .* || "$user" == *. || "$user" == *..* ]] && { valid=false; tags+=("puntos inválidos"); }

    # MX
    local mx; mx="$(dns_query "$dom" MX | sort -n | awk '{print $2}' | head -3 | paste -sd ' ')"
    local accepts=true
    # Sin respuesta del DNS no se puede afirmar que el dominio no tenga correo
    if [[ -z "$mx" ]] && ! [[ "$(dns_status "$dom" MX)" =~ ^(NOERROR|NXDOMAIN)$ ]]; then
        unverified DNS "no respondió al pedir el MX de $dom"
        valid=null; accepts=null; tags+=("DNS sin respuesta: no se pudo comprobar si recibe correo")
    elif [[ -z "$mx" ]]; then
        if [[ -n "$(dns_resolve "$dom")" ]]; then tags+=("sin MX (usa A como fallback)")
        else accepts=false; valid=false; tags+=("el dominio no tiene MX ni A"); fi
    elif [[ "$mx" == "." || "$mx" == "" ]]; then accepts=false; tags+=("null MX: no acepta correo"); fi
    [[ "$accepts" != null ]] && checked DNS
    ui_kv "MX" "${mx:-$( [[ "$accepts" == null ]] && echo "sin comprobar" || echo ninguno)}"

    local kind="corporativo"
    grep -qxF "$dom" "$JANUS_SHARE/disposable_domains.txt" && kind="desechable"
    [[ "$dom" =~ $RELAY_RE ]] && kind="alias/relay"
    [[ "$dom" =~ $FREE_RE ]] && kind="gratuito"
    local role=false; [[ "${user,,}" =~ $ROLE_RE ]] && role=true

    # Proveedor por MX
    local prov="" p
    for p in $mx; do prov="$(dns_sig_match mx "$p" | head -1)"; [[ -n "$prov" ]] && break; done

    # Catch-all aproximado por DNS no es posible: se marca para email_smtp (activo)
    # Patrón del local-part (útil para deducir el formato corporativo)
    local pattern="otro"
    if   [[ "$user" =~ ^[a-z]+\.[a-z]+$ ]]; then pattern="nombre.apellido"
    elif [[ "$user" =~ ^[a-z]\.[a-z]+$ ]]; then pattern="n.apellido"
    elif [[ "$user" =~ ^[a-z][a-z]+$ && ${#user} -le 10 ]] && [[ "$role" == false ]]; then pattern="nombre o napellido"
    elif [[ "$user" =~ ^[a-z]+_[a-z]+$ ]]; then pattern="nombre_apellido"
    elif [[ "$user" =~ ^[a-z]+-[a-z]+$ ]]; then pattern="nombre-apellido"
    elif [[ "$user" =~ [0-9]{2,}$ ]]; then pattern="con números"
    fi

    ui_kv "Válido (sintaxis+DNS)" "$valid"
    ui_kv "Tipo de buzón" "$kind$( [[ "$role" == true ]] && echo " · cuenta de rol")"
    [[ -n "$prov" ]] && ui_kv "Proveedor" "$prov"
    ui_kv "Formato" "$pattern"
    (( ${#tags[@]} )) && ui_warn "${tags[*]}"

    emit email "$e" "$(jq -nc --argjson v "$valid" --argjson a "$accepts" --arg k "$kind" --argjson r "$role" \
        --arg mx "$mx" --arg p "$prov" --arg pat "$pattern" --arg t "$(IFS=';'; echo "${tags[*]}")" \
        '{valid:$v, accepts_mail:$a, mailbox_type:$k, role_account:$r, mx:($mx|split(" ")|map(select(.!=""))),
          provider:$p, local_pattern:$pat, issues:($t|split(";")|map(select(.!=""))), source:"email_validate"}')"
    [[ "$kind" == corporativo ]] && emit domain "$dom" '{"source":"email_domain"}'
    [[ -n "$prov" ]] && emit technology "$prov" "$(jq -nc --arg d "$dom" '{category:"email", domain:$d, source:"mx"}')"
    return 0
}
