#!/usr/bin/env bash
# Pruebas offline de Janus (DNS y HTTP simulados). Uso: ./tests/smoke.sh
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Las pruebas usan jq directamente: si no está en el sistema, el que descargó Janus
command -v jq >/dev/null || PATH="$PATH:${XDG_DATA_HOME:-$HOME/.local/share}/janus/bin"
command -v jq >/dev/null || { echo "Falta jq: sudo apt install -y jq  (o: janus deps jq)"; exit 1; }
export JANUS_HOME="$(mktemp -d)" JANUS_COLOR=never
A="$ROOT/janus.sh"; F="$ROOT/tests/fixtures"; pass=0; failc=0
ok()  { printf '  \e[32mPASS\e[0m %s\n' "$1"; ((pass++)); }
ko()  { printf '  \e[31mFAIL\e[0m %s\n' "$1"; ((failc++)); }
t()   { local name="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else ko "$name"; fi; }
# Janus con red simulada
J() { env -u GITHUB_TOKEN JANUS_MOCK_DIR="$F" JANUS_TEST_ZONE="$F/zone.txt" JANUS_DNS_MODE=dig JANUS_RATE_DELAY=0 \
      PATH="$ROOT/tests/mocks/bin:$PATH" "$A" "$@"; }

echo "Sintaxis"
bad=0
for f in "$ROOT"/janus.sh "$ROOT"/install.sh "$ROOT"/lib/*.sh $(find "$ROOT/modules" -name '*.sh'); do bash -n "$f" 2>/dev/null || { ko "bash -n $f"; bad=1; }; done
(( bad )) || ok "bash -n en todos los scripts"
t "python compila" python3 -m py_compile "$ROOT"/py/janus_py/*.py

echo "Detección de objetivos"
chk() { local got; got="$("$A" --json detect "$1" 2>/dev/null | jq -r .type)"; [[ "$got" == "$2" ]] && ok "$1 -> $2" || ko "$1 -> $2 (obtenido: $got)"; }
chk "+34 600 123 456" phone; chk 0034600123456 phone; chk 600123456 phone
chk john.doe@gmail.com email; chk johndoe99 username; chk "jo hn" unknown

echo "Comandos"
t "version"        "$A" version
t "help"           "$A" help
t "modulos"        "$A" modulos
t "historial vacío" "$A" historial

echo "Búsquedas con red simulada"
OUT="$JANUS_HOME/out.txt"
J buscar "+34 600 123 456" >"$OUT" 2>&1
J johndoe99 >>"$OUT" 2>&1
J buscar john.doe@example.com >>"$OUT" 2>&1
FJ="$JANUS_HOME/data/cases/investigaciones/findings.jsonl"
has() { local d="$1"; shift; if jq -e -s "$@" "$FJ" >/dev/null 2>&1; then ok "$d"; else ko "$d"; fi; }
has "teléfono registrado"               'any(.[]; .type=="phone" and .module=="phone_lookup")'
has "teléfono: enlaces WhatsApp/Telegram" 'any(.[]; .data.tag=="phone_link" and .data.service=="WhatsApp")'
has "teléfono: Signal y presencia pública"   'any(.[]; .data.service=="Signal") and any(.[]; .data.group=="presencia" and .data.service=="Google Maps")'
has "teléfono: directorios del país (ES)"   'any(.[]; .data.service=="Tellows" and (.value|test("tellows\\.es/num/600123456$"))) and any(.[]; .data.service=="ListaSpam")'
has "teléfono: dorks con formatos"      'any(.[]; .module=="dorks" and .target=="+34600123456")'
has "usuario: GitHub (API)"             'any(.[]; .type=="social_profile" and .value=="https://github.com/johndoe99")'
has "usuario: Chess.com confianza alta" 'any(.[]; .data.network=="Chess.com" and .data.confidence=="high")'
has "github: email de commits"          'any(.[]; .type=="email" and .value=="john.doe@example.com" and .data.source=="github_commits")'
has "github: noreply filtrado"          'all(.[]; (.value|test("noreply")|not))'
has "email: validación + proveedor"     'any(.[]; .module=="email_validate" and (.data.provider|test("Microsoft")))'
has "email: alias desde parte local"    'any(.[]; .type=="username" and .value=="john.doe")'
has "email: filtraciones LeakCheck"     'any(.[]; .type=="breach" and .value=="Canva.com")'
has "nunca se guardan contraseñas"      'all(.[]; (.data|tostring|test("\"password\":\"")|not))'
has "activos desactivados por defecto"  'all(.[]; .module!="email_smtp" and .module!="email_accounts")'
has "WhatsMyName: firma de existe"     'any(.[]; .data.source=="whatsmyname" and .data.network=="SiteYes")'
has "WhatsMyName: POST con cabeceras"   'any(.[]; .data.source=="whatsmyname" and .data.network=="SitePost")'
has "WhatsMyName: descarta m_string"    'all(.[]; .data.network!="SiteNo")'
has "WhatsMyName: descarta código"      'all(.[]; .data.network!="SiteCode")'
has "sherlock integrado"                'any(.[]; .data.source=="sherlock" and .data.network=="Reddit")'
has "maigret: solo perfiles Claimed"    'any(.[]; .data.source=="maigret" and .data.network=="Steam") and all(.[]; .data.network!="Pinterest")'
has "maigret: datos del perfil"         'any(.[]; .type=="person" and .value=="Johnny D")'
has "sin duplicados entre fuentes"      '[.[] | select(.type=="social_profile" and .module=="username_check" and (.value|test("github.com/johndoe99")))] | length == 1'
t "ficha: sección teléfono"     grep -q "FICHA · TELÉFONO" "$OUT"
t "ficha: perfiles encontrados" grep -q "PERFILES ENCONTRADOS" "$OUT"
t "ficha: github"               grep -q "◆ GITHUB" "$OUT"
t "ficha: filtraciones"         grep -q "FILTRACIONES (2)" "$OUT"
t "ficha: contraseña expuesta"  grep -q "contraseña expuesta" "$OUT"
t "historial con 3 búsquedas"   bash -c "'$A' historial 2>&1 | grep -c 'john\|+34' | grep -qx 3"
t "ver nº 1"                    bash -c "'$A' ver 1 2>&1 | grep -q FICHA"
t "json por stdout"             bash -c "env JANUS_MOCK_DIR='$F' JANUS_DNS_MODE=dig PATH='$ROOT/tests/mocks/bin:$PATH' '$A' --json johndoe99 | jq -se 'length > 3'"
t "ficha: datos extraídos"      grep -q "DATOS EXTRAÍDOS DE LOS PERFILES" "$OUT"
t "doctor: herramientas"        bash -c "'$A' deps check 2>&1 | grep -q 'Herramientas de mayor alcance'"
if command -v script >/dev/null; then
    # Lo que escribe el usuario debe verse en pantalla (se dibuja en la terminal, no en $(...))
    ( sleep 1.5; printf '3\n'; sleep 1; printf 'ECOVISIBLE'; sleep 1; printf '\n'; sleep 3; printf '0\n0\n' ) \
        | env JANUS_MOCK_DIR="$F" JANUS_DNS_MODE=dig PATH="$ROOT/tests/mocks/bin:$PATH" TERM=xterm \
          timeout 30 script -qc "'$A' --no-color" /dev/null >"$JANUS_HOME/tty.txt" 2>&1
    t "se ve lo que se escribe"  bash -c "sed 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\r/\n/g' '$JANUS_HOME/tty.txt' | grep -q '❯ Nombre de usuario ECOVISIBLE'"
fi
echo "Perfiles: verificación, datos, relación y enlazados"
has "control: web que responde a todo -> quizás" 'any(.[]; .data.network=="SiteAll" and .data.verdict=="maybe" and (.data.flags|index("control")))'
has "antibots -> quizás"                  'any(.[]; .data.network=="SiteBot" and .data.verdict=="maybe" and (.data.flags|index("antibot")))'
has "página de error -> descartado"       'all(.[]; .data.network!="SiteErr")'
has "veredicto y % de confianza"          'any(.[]; .data.network=="GitHub" and .data.verdict=="found" and .data.score>=85)'
has "datos del perfil (nombre y bio)"     'any(.[]; .data.network=="Reddit" and .data.display_name=="John Doe" and (.data.bio|test("DevOps")))'
has "relación: misma foto y nombre"       'any(.[]; .data.tag=="profile_group" and ([.data.members[].network]|sort)==["GitHub","Reddit"] and (.data.reasons|index("misma foto")))'
has "enlazados desactivados por defecto"  'all(.[]; .data.tag!="linked_username")'
t "ficha: grupos y quizás"      bash -c "grep -q 'MISMA PERSONA' '$OUT' && grep -q 'quizás: responde igual' '$OUT'"
RJ="$JANUS_HOME/rec.jsonl"
JANUS_RECURSE=1 J --json -q johndoe99 >"$RJ" 2>/dev/null
t "enlazados: usuario desde la bio"     jq -se 'any(.[]; .data.tag=="linked_username" and .value=="jdoe99" and (.data.source|test("GitHub")))' "$RJ"
t "enlazados: perfiles del enlazado"    jq -se 'any(.[]; .type=="social_profile" and .data.username=="jdoe99" and .data.network=="Chess.com" and .data.via=="GitHub")' "$RJ"
JANUS_RECURSE=1 J -R johndoe99 >"$JANUS_HOME/rec.txt" 2>&1
t "ficha: usuarios enlazados"   grep -q "USUARIOS ENLAZADOS DESDE LAS BIOS" "$JANUS_HOME/rec.txt"
echo "Barra de progreso y webs colgadas"
t "barra: el módulo llega al 100 %"      bash -c "grep -q '^P 100 ' $JANUS_HOME/data/cases/*/runs/*/username_check/.progress"
t0=$SECONDS; JANUS_STALL_SECS=4 J -q slowuser >/dev/null 2>&1
t "maigret: como en la 2.3.2 (15 s, top 500)" bash -c "grep -q -- '--top-sites 500' $JANUS_HOME/data/cases/*/runs/*/username_check/maigret/args.txt && grep -q -- '--timeout 15' $JANUS_HOME/data/cases/*/runs/*/username_check/maigret/args.txt && ! grep -q -- '--no-recursion' $JANUS_HOME/data/cases/*/runs/*/username_check/maigret/args.txt"
t "una web colgada no atasca la búsqueda" bash -c "(( $SECONDS - $t0 < 30 ))"
echo "Fuentes que no responden ≠ resultado limpio"
has "403 sin curl_cffi: no se da por existente" 'all(.[]; .data.network!="SiteBlocked")'
t "403 sin curl_cffi: búsqueda marcada incompleta" jq -e '.partial and any(.unverified[]; .source=="Perfiles")' $(ls -d "$JANUS_HOME"/data/cases/*/runs/*johndoe99*/username_check | head -1)/status.json
has "WhatsMyName alterado: nunca pide la red interna" 'all(.[]; .data.network!="SiteInternal")'
# Red caída: todas las peticiones simuladas devuelven 000 (sin conexión)
mkdir -p "$JANUS_HOME/offline/http"; cp "$F/zone.txt" "$JANUS_HOME/offline/"; : >"$JANUS_HOME/offline/http/vacio"
printf '.\thttp/vacio\t000\n' >"$JANUS_HOME/offline/mock.map"
EMP="$JANUS_HOME/off.txt"
env -u GITHUB_TOKEN JANUS_MOCK_DIR="$JANUS_HOME/offline" JANUS_TEST_ZONE="$F/zone.txt" JANUS_DNS_MODE=dig JANUS_RATE_DELAY=0 \
    PATH="$ROOT/tests/mocks/bin:$PATH" "$A" juan.perez@gmail.com >"$EMP" 2>&1 || true
t "sin conexión: no dice «no aparece»"     bash -c "! grep -q 'No aparece' '$EMP' && grep -q 'NO SE PUDO COMPROBAR' '$EMP'"
t "sin conexión: módulos «incompletos»"   grep -q "incompletos" "$EMP"
echo "Segundo intento antibots (curl_cffi simulado)"
CJ="$JANUS_HOME/cffi.jsonl"
JANUS_CFFI_MOCK="$F/cffi.map" J --json -q johndoe99 >"$CJ" 2>/dev/null
t "curl_cffi: recupera un sitio que dio 403" jq -se 'any(.[]; .data.network=="SiteBlocked" and .data.verdict=="found")' "$CJ"
t "curl_cffi: reabre una página con antibots" jq -se 'any(.[]; .data.network=="SiteBot" and .data.verdict=="found" and (.data.flags|index("cffi")))' "$CJ"
t "curl_cffi: solo URLs públicas" bash -c "cd '$ROOT/py' && python3 -c 'from janus_py.netsafe import is_public_url as f; import sys; sys.exit(0 if f(\"https://example.com/a\") and not any(map(f,[\"http://127.0.0.1/\",\"http://10.0.0.1/\",\"http://[::1]/\",\"http://169.254.169.254/\",\"http://0x7f000001/\",\"http://router.local/\",\"file:///etc/passwd\"])) else 1)'"
echo "Contraseñas (HIBP k-anonimato)"
PW="$JANUS_HOME/pw.txt"
printf 'password123\n' | JANUS_LOG_LEVEL=DEBUG J clave --stdin >"$PW" 2>&1; rc=$?
[[ $rc -eq 1 ]] && grep -q "FILTRADA" "$PW" && grep -q "2.254.650\|2,254,650\|2254650" "$PW" && ok "contraseña filtrada + nº de veces" || ko "contraseña filtrada + nº de veces"
printf 'Zq8#unaFraseLarga-2026\n' | J clave --stdin >"$PW" 2>&1; rc=$?
[[ $rc -eq 0 ]] && grep -q "NO FILTRADA" "$PW" && ok "contraseña no filtrada" || ko "contraseña no filtrada"
! grep -rq "password123\|unaFraseLarga" "$JANUS_HOME" --exclude=pw.txt --exclude=out.txt && ok "la contraseña no se guarda en ningún sitio" || ko "la contraseña no se guarda en ningún sitio"
grep -rq "pwnedpasswords.com/range/CBFDA" "$JANUS_HOME/data/logs" 2>/dev/null && ! grep -rq "CBFDAC6008F9" "$JANUS_HOME/data/logs" && ok "solo se envían 5 caracteres del hash" || ko "solo se envían 5 caracteres del hash"
J clave password123 >/dev/null 2>&1; [[ $? -eq 2 ]] && ! grep -rq "password123" "$JANUS_HOME/data/logs" && ok "rechaza la contraseña como argumento" || ko "rechaza la contraseña como argumento"
t "permisos API keys 600"       test "$(stat -c %a "$JANUS_HOME/config/apikeys.conf")" = 600

rm -rf -- "$JANUS_HOME"
echo; echo "Resultado: $pass OK, $failc fallos"; (( failc == 0 ))
