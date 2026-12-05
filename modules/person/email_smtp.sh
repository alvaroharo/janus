#!/usr/bin/env bash
# @name      email_smtp
# @category  person
# @targets   email
# @desc      Verificación SMTP (RCPT TO) contra el MX: existe / no existe / catch-all, sin enviar correo
# @deps      python3
# @mode      active
# @timeout   120
# @version   1.0
# =============================================================================
#  Activo: conecta al servidor de correo del objetivo (TCP/25). Muchas redes
#  domésticas, VPS y WSL bloquean la salida por el puerto 25: si da timeout es eso.
#  Microsoft 365 y Google suelen aceptar todo en RCPT (resultado "no concluyente").
# =============================================================================

run() {
    local e="$JANUS_TARGET" dom mx
    dom="$(domain_from_email "$e")"
    mx="$(dns_query "$dom" MX | sort -n | awk '{print $2}' | head -1)"
    [[ -z "$mx" ]] && skip "el dominio no tiene MX"
    offline_test && skip "modo pruebas: sin conexiones reales"
    (( JANUS_USE_TOR )) && skip "Tor no permite conexiones SMTP salientes (puerto 25)"
    [[ -n "$JANUS_PROXY" ]] && skip "SMTP no puede ir por el proxy (puerto 25 directo): se omite para no exponer tu IP"
    ui_kv "MX" "$mx"

    local res
    res="$(timeout 60 python3 - "$mx" "$e" "$dom" "${JANUS_SMTP_HELO:-mail.example.org}" "${JANUS_SMTP_FROM:-verify@example.org}" <<'PY'
import json, random, smtplib, socket, string, sys
mx, email, dom, helo, sender = sys.argv[1:6]
out = {"mx": mx}
try:
    s = smtplib.SMTP(mx, 25, timeout=15)
    s.ehlo(helo)
    if s.has_extn("starttls"):
        try:
            s.starttls(); s.ehlo(helo); out["starttls"] = True
        except Exception:
            out["starttls"] = False
    out["banner"] = (s.ehlo_resp or b"").decode(errors="replace")[:200]
    s.mail(sender)
    code, msg = s.rcpt(email)
    out["rcpt_code"], out["rcpt_msg"] = code, msg.decode(errors="replace")[:200]
    rnd = "".join(random.choices(string.ascii_lowercase + string.digits, k=14)) + "@" + dom
    c2, _ = s.rcpt(rnd)
    out["random_code"] = c2
    s.quit()
except (socket.timeout, TimeoutError):
    out["error"] = "timeout (¿puerto 25 bloqueado en tu red?)"
except Exception as exc:
    out["error"] = str(exc)[:200]
print(json.dumps(out))
PY
)" || true
    json_ok "$res" || fail "sin respuesta del verificador"
    printf '%s' "$res" | save_raw smtp.json
    local err code rnd verdict
    err="$(jget "$res" .error)"; [[ -n "$err" ]] && fail "$err"
    code="$(jget "$res" .rcpt_code)"; rnd="$(jget "$res" .random_code)"
    if [[ "$code" == 25* && "$rnd" == 25* ]]; then verdict="catch-all (acepta cualquier dirección: no concluyente)"
    elif [[ "$code" == 25* ]]; then verdict="EXISTE"
    elif [[ "$code" =~ ^55[0-4]$ ]]; then verdict="NO existe"
    else verdict="no concluyente ($code)"; fi
    ui_kv "RCPT" "$code $(jget "$res" .rcpt_msg)"
    ui_kv "Resultado" "$verdict"
    ui_kv "STARTTLS" "$(jget "$res" .starttls)"
    emit email "$e" "$(jq -c --arg v "$verdict" '{smtp_verdict:$v, rcpt_code, random_code, mx, starttls, source:"email_smtp"}' <<<"$res")"
    [[ "$code" == 25* && "$rnd" == 25* ]] && emit note "El dominio $dom es catch-all" '{"tag":"catch_all"}'
    return 0
}
