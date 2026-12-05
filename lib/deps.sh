#!/usr/bin/env bash
# =============================================================================
#  Janus - lib/deps.sh
#  Comprobación e instalación de dependencias (Kali / Debian).
# =============================================================================
[[ -n "${_JANUS_DEPS_LOADED:-}" ]] && return 0
_JANUS_DEPS_LOADED=1

readonly DEPS_CATALOG="$JANUS_SHARE/deps.catalog"

_dep_present() {
    local cmd="$1"
    case "$cmd" in
        python3-venv) python3 -c 'import venv, ensurepip' 2>/dev/null ;;
        *) have "$cmd" || [[ -x "$JANUS_VENV/bin/$cmd" ]] ;;
    esac
}

# Ruta a un ejecutable (PATH o venv de Janus)
dep_bin() { if have "$1"; then command -v "$1"; elif [[ -x "$JANUS_VENV/bin/$1" ]]; then printf '%s' "$JANUS_VENV/bin/$1"; fi; }

# deps_check [--quiet] -> rc 1 si falta algo obligatorio
deps_check() {
    local quiet=0; [[ "${1:-}" == "--quiet" ]] && quiet=1
    local cmd pkg level desc rows=() miss_req=0 miss_opt=0 st
    while IFS='|' read -r cmd pkg level desc; do
        [[ -z "$cmd" || "$cmd" == \#* ]] && continue
        if [[ "$cmd" == jq ]] && have jq && [[ "$(_jq_try jq)" != ok ]]; then
            st="${C_RED}✘ NO FUNCIONA${C_RST}"; (( miss_req++ ))
        elif _dep_present "$cmd"; then
            st="${C_GRN}✔ OK${C_RST}"
            [[ "$cmd" == jq ]] && st+=" ${C_GRY}$(jq --version 2>/dev/null)${C_RST}"
        elif [[ "$cmd" == jq && -n "${JANUS_DEFER_JQ:-}" ]]; then
            st="${C_YEL}○ copia propia a continuación${C_RST}"
        elif [[ "$level" == required ]]; then
            st="${C_RED}✘ FALTA${C_RST}"; (( miss_req++ ))
        else
            st="${C_YEL}○ opcional${C_RST}"; (( miss_opt++ ))
        fi
        rows+=("$cmd|$pkg|$level|$st|$desc")
    done <"$DEPS_CATALOG"

    # Entorno Python
    local venv_st
    if [[ -x "$JANUS_VENV/bin/python" ]]; then venv_st="${C_GRN}✔ $JANUS_VENV${C_RST}"
    elif [[ -n "${JANUS_DEFER_PY:-}" ]]; then venv_st="${C_YEL}○ se crea a continuación${C_RST}"
    else venv_st="${C_YEL}○ no creado (janus deps install)${C_RST}"; fi

    if (( ! quiet )); then
        ui_section "Dependencias"
        ui_table "COMANDO|PAQUETE|NIVEL|ESTADO|USO" "${rows[@]}"
        printf '\n' >&2
        ui_kv "Entorno Python" "$venv_st"
        ui_kv "Obligatorias que faltan" "$miss_req"
        ui_kv "Opcionales que faltan" "$miss_opt"
        (( miss_req || miss_opt )) && ui_info "Instala lo que falta con: ${C_BOLD}janus deps install${C_RST}"
    fi
    (( miss_req == 0 ))
}

# Usado por los módulos: deps_require dig whois || return 2
deps_require() {
    local c missing=()
    for c in "$@"; do _dep_present "$c" || missing+=("$c"); done
    if (( ${#missing[@]} )); then
        log_warn "[${JANUS_MOD_NAME:-janus}] Faltan dependencias: ${missing[*]} (janus deps install)"
        return 1
    fi
}

_sudo() { if (( EUID == 0 )); then "$@"; elif have sudo; then sudo "$@"; else die "Necesito root o sudo para instalar paquetes"; fi; }

is_kali() { grep -qi '^ID=kali' ${JANUS_OSREL:-/etc/os-release} 2>/dev/null; }

# Clave de firma de los repositorios de Kali (cambió en abril de 2025)
readonly KALI_KEYRING_URL="https://archive.kali.org/archive-keyring.gpg"
readonly KALI_KEYRING="/usr/share/keyrings/kali-archive-keyring.gpg"
readonly KALI_NEW_KEY="ED65462EC8D5E4C5"

kali_fix_keyring() {
    local tmp; tmp="$(mktemp)"
    log_info "Descargando el nuevo keyring de Kali desde $KALI_KEYRING_URL"
    curl -fsSL --max-time 30 "$KALI_KEYRING_URL" -o "$tmp" || { log_error "No se pudo descargar el keyring"; rm -f "$tmp"; return 1; }
    # Verifica que contiene la clave nueva antes de instalarlo
    if have gpg && ! gpg --show-keys --with-colons "$tmp" 2>/dev/null | grep -q "$KALI_NEW_KEY"; then
        log_error "El fichero descargado no contiene la clave $KALI_NEW_KEY: no lo instalo"; rm -f "$tmp"; return 1
    fi
    _sudo install -m 644 "$tmp" "$KALI_KEYRING" && rm -f "$tmp" && log_ok "Keyring de Kali actualizado"
}

# apt-get update con diagnóstico (y arreglo de la clave de Kali si hace falta)
deps_apt_update() {
    local out="$JANUS_TMP/apt-update.log"
    log_info "Actualizando el índice de paquetes (apt-get update)…"
    _sudo env LC_ALL=C apt-get update >"$out" 2>&1
    local rc=$?
    if (( rc == 0 )) && ! grep -qE 'NO_PUBKEY|Missing key|EXPKEYSIG|is not signed|signature verification|Failed to fetch|Could not resolve' "$out"; then
        log_ok "Índice de paquetes actualizado"; return 0
    fi
    cat "$out" >>"$JANUS_LOG_DIR/apt-update.log" 2>/dev/null
    ui_warn "apt-get update ha fallado:"
    grep -E '^(E|W|Err):|NO_PUBKEY|Missing key' "$out" | head -6 | sed 's/^/      /' >&2
    if is_kali && grep -qE "NO_PUBKEY|Missing key|EXPKEYSIG|is not signed|signature verification|$KALI_NEW_KEY|827C8569F2518CC677FECA1AED65462EC8D5E4C5" "$out"; then
        ui_warn "Causa: tu Kali tiene la clave antigua de los repositorios (Kali la cambió en abril de 2025)."
        ui_info "Arreglo oficial: sudo wget $KALI_KEYRING_URL -O $KALI_KEYRING"
        if [[ -t 0 ]] && ui_confirm "¿Lo aplico ahora?" s; then
            kali_fix_keyring && _sudo env LC_ALL=C apt-get update >"$out" 2>&1 && ! grep -qE 'NO_PUBKEY|Missing key|is not signed' "$out" \
                && { log_ok "apt-get update funciona de nuevo"; return 0; }
            log_error "Sigue fallando: revisa $JANUS_LOG_DIR/apt-update.log"
        fi
    elif grep -qE 'Could not resolve|Failed to fetch|Temporary failure' "$out"; then
        ui_info "No se llega a los repositorios: revisa DNS/proxy o /etc/apt/sources.list"
        is_kali && ui_info "En Kali debe contener: deb http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware"
    fi
    return 1
}

# deps_install [--all] [--no-python]
deps_install() {
    local all=0 nopy=0 nojq=0 a
    for a in "$@"; do case "$a" in --all) all=1 ;; --no-python) nopy=1 ;; --no-jq) nojq=1 ;; esac; done
    have apt-get || die "Este instalador está pensado para Kali/Debian (apt-get no encontrado)"

    local cmd pkg level desc pkgs=()
    while IFS='|' read -r cmd pkg level desc; do
        [[ -z "$cmd" || "$cmd" == \#* ]] && continue
        _dep_present "$cmd" && continue
        [[ "$cmd" == jq ]] && continue        # jq: binario oficial propio (ver abajo), no APT
        [[ "$level" == optional && $all -eq 0 ]] && continue
        pkgs+=("$pkg")
    done <"$DEPS_CATALOG"

    if (( ! all )); then
        local opt_missing=()
        while IFS='|' read -r cmd pkg level desc; do
            [[ -z "$cmd" || "$cmd" == \#* || "$level" != optional ]] && continue
            _dep_present "$cmd" || opt_missing+=("$pkg")
        done <"$DEPS_CATALOG"
        if (( ${#opt_missing[@]} )) && [[ -t 0 ]]; then
            ui_info "Herramientas opcionales no instaladas: ${opt_missing[*]}"
            ui_confirm "¿Instalar también las opcionales? (recomendado)" s && pkgs+=("${opt_missing[@]}")
        fi
    fi

    # Para compilar lxml (lo necesita maigret) si pip no encuentra una versión ya compilada
    # para tu Python: sin estas librerías falla con "libxml2 and libxslt development packages"
    local b; for b in libxml2-dev libxslt1-dev python3-dev; do
        dpkg-query -W -f='${Status}' "$b" 2>/dev/null | grep -q "install ok installed" || pkgs+=("$b")
    done

    # python3-venv: en Debian/Kali el módulo ensurepip va en python3.X-venv
    if [[ " ${pkgs[*]} " == *" python3-venv "* ]]; then
        local pyv; pyv="$(python3 -c 'import sys; print(f"{sys.version_info[0]}.{sys.version_info[1]}")' 2>/dev/null)"
        [[ -n "$pyv" ]] && pkgs+=("python$pyv-venv")
    fi

    if (( ${#pkgs[@]} )); then
        mapfile -t pkgs < <(printf '%s\n' "${pkgs[@]}" | sort -u)
        deps_apt_update || log_warn "Sigo con el índice de paquetes que hay en caché (puede estar desactualizado)"
        log_info "Instalando paquetes APT: ${pkgs[*]}"
        local p failed=() why
        if ! _sudo env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${pkgs[@]}" >"$JANUS_TMP/apt.log" 2>&1; then
            # Uno a uno, para que un paquete que no existe no bloquee al resto
            for p in "${pkgs[@]}"; do
                dpkg -s "$p" >/dev/null 2>&1 && continue
                if ! _sudo env LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$p" >"$JANUS_TMP/apt_$p.log" 2>&1; then
                    why="$(grep -m1 -E '^E: ' "$JANUS_TMP/apt_$p.log" | cut -c4-120)"
                    failed+=("$p")
                    ui_warn "  $p: ${why:-error desconocido (ver log)}"
                    cat "$JANUS_TMP/apt_$p.log" >>"$JANUS_LOG_DIR/apt-install.log" 2>/dev/null
                fi
            done
        fi
        if (( ${#failed[@]} )); then
            log_warn "No se pudieron instalar: ${failed[*]}  (detalle en ${JANUS_LOG_HINT:-$JANUS_LOG_DIR}/apt-install.log)"
            if grep -qh 'Unable to locate package\|has no installation candidate' "$JANUS_TMP"/apt_*.log 2>/dev/null; then
                ui_info "Esos paquetes no existen en los repositorios que tienes activos: faltan repositorios o son de otra distro."
                deps_repo_hint
            fi
            if grep -qh 'held broken packages\|unmet dependencies\|Depends:' "$JANUS_TMP"/apt_*.log 2>/dev/null; then
                ui_info "Dependencias rotas: tu Kali está desactualizada. Ejecuta: sudo apt full-upgrade -y  y repite"
            fi
        fi
    else
        log_ok "Todos los paquetes APT necesarios están instalados"
    fi
    if ! have jq && (( ! nojq )); then
        log_info "jq: descargo el binario oficial (GitHub jqlang/jq, verificado con SHA-256) solo para Janus"
        deps_jq_static || log_error "Sin jq Janus no funciona: prueba de nuevo con: janus deps jq"
    fi

    (( nopy )) || deps_python_setup
    JANUS_DEFER_PY=$( (( nopy )) && echo 1 ) JANUS_DEFER_JQ=$( (( nojq )) && echo 1 ) deps_check
}

# Crea el venv (Kali usa PEP 668: no se instala con pip en el sistema)
deps_python_setup() {
    local req="$JANUS_PY_DIR/requirements.txt"
    # Un venv creado a medias (sin pip) por falta de python3-venv se borra y se rehace
    if [[ -d "$JANUS_VENV" ]] && ! "$JANUS_VENV/bin/python" -m pip --version >/dev/null 2>&1; then
        log_warn "Entorno Python incompleto en $JANUS_VENV: lo recreo"
        [[ "$JANUS_VENV" == */janus/venv ]] && rm -rf -- "$JANUS_VENV"
    fi
    if [[ ! -x "$JANUS_VENV/bin/python" ]]; then
        log_info "Creando entorno virtual Python en $JANUS_VENV"
        if ! python3 -m venv "$JANUS_VENV" >"$JANUS_TMP/venv.log" 2>&1; then
            local pyv; pyv="$(python3 -c 'import sys; print(f"{sys.version_info[0]}.{sys.version_info[1]}")')"
            rm -rf -- "$JANUS_VENV"
            log_error "No se pudo crear el entorno Python: falta el paquete python$pyv-venv"
            ui_info "Instálalo con: sudo apt install -y python3-venv python$pyv-venv   y repite: janus deps python"
            return 1
        fi
    fi
    log_info "Instalando dependencias Python"
    "$JANUS_VENV/bin/python" -m pip install -q --upgrade pip || true
    "$JANUS_VENV/bin/python" -m pip install -q -r "$req" \
        && log_ok "Dependencias Python instaladas" \
        || log_warn "Algunas dependencias Python fallaron"
    # Pillow (opcional): reconocer la misma foto de perfil aunque esté redimensionada
    "$JANUS_VENV/bin/python" -m pip install -q "Pillow>=10,<13" >/dev/null 2>&1 \
        || log_warn "Pillow no se pudo instalar: la relación entre perfiles solo detectará fotos idénticas"
    # curl_cffi (opcional): segundo intento con la huella TLS de Chrome en webs con antibots
    "$JANUS_VENV/bin/python" -m pip install -q "curl_cffi>=0.7,<1" >/dev/null 2>&1 \
        || log_warn "curl_cffi no se pudo instalar: sin segundo intento en webs con antibots"
    if [[ -f "$JANUS_PY_DIR/requirements-extra.txt" ]] && [[ -t 0 ]] \
        && ui_confirm "¿Instalar holehe (cuentas de un email) y maigret (usuarios en +2500 sitios)? Recomendado" s; then
        # Una a una (si falla maigret, holehe se instala igual); --prefer-binary evita compilar
        # cuando hay una versión ya compilada; la salida de pip va al log, no a la pantalla
        local plog="$JANUS_LOG_DIR/pip-install.log" req_line name failed=() need_dev=0
        while IFS= read -r req_line; do
            req_line="${req_line%%#*}"; req_line="${req_line//[[:space:]]/}"
            [[ -n "$req_line" ]] || continue
            name="${req_line%%[<>=]*}"
            local cur; cur="$(mktemp "$JANUS_TMP/pip.XXXXXX")"
            if ui_spin "Instalando $name…" _pip_to_log "$cur" "$req_line"; then
                log_ok "$name instalado"
            elif [[ "$name" == maigret ]] && grep -q "lxml" "$cur" \
                && ui_spin "maigret: lxml 5 no compila en tu Python, probando con lxml 6…" _maigret_lxml6 "$cur" "$req_line"; then
                log_ok "maigret instalado (con lxml 6: tu Python no tiene lxml 5 compilado)"
            else
                failed+=("$name")
                grep -q "development packages are installed" "$cur" && need_dev=1
            fi
            cat "$cur" >>"$plog"; rm -f "$cur"
        done <"$JANUS_PY_DIR/requirements-extra.txt"
        if (( ${#failed[@]} )); then
            log_warn "No se pudo instalar: ${failed[*]} (detalle en ${JANUS_LOG_HINT:-$JANUS_LOG_DIR}/pip-install.log)"
            # Solo si pip dijo de verdad que faltan las librerías (no por cualquier fallo de lxml)
            if (( need_dev )); then
                ui_info "Falta lo necesario para compilar lxml. Arréglalo con:"
                ui_info "  sudo apt install -y libxml2-dev libxslt1-dev python3-dev && janus deps python"
            fi
        fi
    fi
}

# _pip_to_log LOG PAQUETE: pip install sin llenar la pantalla (la salida va al log)
_pip_to_log() { "$JANUS_VENV/bin/python" -m pip install --prefer-binary "$2" >>"$1" 2>&1; }

# _maigret_lxml6 LOG REQUISITO: maigret con lxml 6 ya compilado.
# maigret 0.5 pide lxml<6, pero lxml 5 no tiene versión compilada para Python 3.14 y su código
# ya no compila con los GCC actuales. lxml 6 mantiene la misma API: se instala primero, luego
# maigret sin dependencias y después el resto de sus dependencias (todas menos lxml).
_maigret_lxml6() {
    local plog="$1" spec="$2" py="$JANUS_VENV/bin/python" deps=()
    "$py" -m pip install --prefer-binary "lxml>=6,<7" >>"$plog" 2>&1 || return 1
    "$py" -m pip install --no-deps "$spec" >>"$plog" 2>&1 || return 1
    mapfile -t deps < <("$py" - <<'PYX'
import importlib.metadata as m, re
for r in m.requires("maigret") or []:
    if "extra ==" in r:
        continue
    if re.split(r"[\s<>=!;\[~(]", r, maxsplit=1)[0].lower() == "lxml":
        continue
    print(r)
PYX
)
    (( ${#deps[@]} )) && { "$py" -m pip install --prefer-binary "${deps[@]}" >>"$plog" 2>&1 || return 1; }
    "$JANUS_VENV/bin/maigret" --version >>"$plog" 2>&1
}

# -----------------------------------------------------------------------------
#  jq: Janus depende de él en casi todo. Se comprueba al arrancar con un filtro
#  que usa las mismas funciones que los módulos, y se diagnostican los fallos
#  típicos de entornos personalizados (~/.jq, versiones antiguas, otro PATH).
# -----------------------------------------------------------------------------
_JQ_TEST_FILTER='[1,2] as $n | {a:($n|join(",")), b:("AB"|ascii_downcase), c:("x y"|@uri),
  d:("Abc"|test("^a";"i")), e:([{k:1},{k:1}]|unique_by(.k)|length), f:("abcdef"|.[0:3]),
  g:(reduce (1,2,3) as $x (0; .+$x)), h:($j.z), i:("a\tb"|split("\t")|length)}
  | select(.a=="1,2" and .b=="ab" and .c=="x%20y" and .d and .e==1 and .f=="abc" and .g==6 and .h==1 and .i==2) | "ok"'

_jq_try() { "$@" -nr --argjson j '{"z":1}' "$_JQ_TEST_FILTER" 2>&1; }

jq_selftest() {
    local out bin
    bin="$(type -P jq 2>/dev/null)"
    if [[ -z "$bin" ]]; then
        if have gojq; then
            jq() { gojq "$@"; }; export -f jq
            log_warn "jq no está instalado: uso gojq como sustituto (instala jq: sudo apt install jq)"
            return 0
        fi
        log_error "jq no está instalado y Janus lo necesita: sudo apt install -y jq"
        return 1
    fi
    out="$(_jq_try "$bin")"
    [[ "$out" == ok ]] && return 0

    # Fallo: diagnóstico
    local ver; ver="$("$bin" --version 2>&1 | head -1)"
    # ~/.jq se carga automáticamente en cada programa jq: si tiene errores, rompe todo
    # (HOME apunta a una ruta que no existe: jq no carga ningún ~/.jq, ni uno ajeno en /tmp)
    if [[ -f "$HOME/.jq" ]] && [[ "$(HOME=/nonexistent/janus _jq_try "$bin")" == ok ]]; then
        jq() { HOME=/nonexistent/janus command jq "$@"; }; export -f jq
        log_warn "Tu ~/.jq rompe jq ($(head -c 120 <<<"$out" | tr '\n' ' ')). Janus lo ignora en sus llamadas."
        return 0
    fi
    log_error "jq no funciona correctamente ($ver en $bin)"
    printf '      %s\n' "$(head -3 <<<"$out")" >&2
    case "$ver" in
        jq-1.[0-5]*) ui_info "Tu jq es demasiado antiguo: Janus necesita jq 1.6 o superior" ;;
    esac
    local all; all="$(type -aP jq | paste -sd ' ')"
    [[ "$all" == *" "* ]] && ui_info "Hay varios jq en tu PATH ($all): Janus usa el primero ($bin)"
    [[ "$bin" != /usr/bin/jq && -x /usr/bin/jq ]] && ui_info "Prueba con el del sistema: PATH=/usr/bin:\$PATH janus doctor"
    [[ -n "${JQ_COLORS:-}" ]] && ui_info "Tienes JQ_COLORS=$JQ_COLORS definido; si es inválido, prueba: unset JQ_COLORS"
    return 1
}

# Repositorios esperados según la distribución
deps_repo_hint() {
    local id code
    id="$(. "${JANUS_OSREL:-/etc/os-release}" 2>/dev/null; echo "${ID:-}")"
    { [[ -e /etc/parrot-version ]] || grep -qi parrot "${JANUS_OSREL:-/etc/os-release}" 2>/dev/null; } && id=parrot
    code="$(. "${JANUS_OSREL:-/etc/os-release}" 2>/dev/null; echo "${VERSION_CODENAME:-}")"
    local repos
    repos="$(grep -rhE '^[[:space:]]*deb[[:space:]]' /etc/apt/sources.list /etc/apt/sources.list.d/*.list 2>/dev/null | head -10
             grep -hE '^(URIs|Suites|Components):' /etc/apt/sources.list.d/*.sources 2>/dev/null | head -9)"
    if [[ -n "${repos//[[:space:]]/}" ]]; then
        ui_info "Repositorios activos:"; sed 's/^/      /' <<<"$repos" >&2
    else
        ui_warn "No tienes NINGÚN repositorio activo (todo comentado): APT no puede instalar nada."
    fi
    case "$id" in
        parrot)
            ui_info "En Parrot, /etc/apt/sources.list.d/parrot.list debe tener (codename ${code:-echo}):"
            printf '      deb https://deb.parrot.sh/parrot %s main contrib non-free non-free-firmware\n' "${code:-echo}" >&2
            printf '      deb https://deb.parrot.sh/direct/parrot %s-security main contrib non-free non-free-firmware\n' "${code:-echo}" >&2
            printf '      deb https://deb.parrot.sh/parrot %s-backports main contrib non-free non-free-firmware\n' "${code:-echo}" >&2
            ui_info "Después: sudo apt update && sudo apt full-upgrade -y && janus deps install" ;;
        kali)
            ui_info "En Kali, /etc/apt/sources.list debe tener:"
            printf '      deb http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware\n' >&2 ;;
        debian|ubuntu)
            ui_info "Las herramientas de seguridad (amass, subfinder, dnsx...) no están en $id: Janus funciona igual sin ellas." ;;
    esac
}

# jq estático oficial (https://github.com/jqlang/jq/releases), verificado con su sha256sum.txt
JANUS_JQ_VERSION="${JANUS_JQ_VERSION:-1.7.1}"
deps_jq_static() {
    local arch asset base tmp
    case "$(uname -m)" in
        x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; armv7l|armhf) arch=armhf ;;
        i?86) arch=i386 ;; *) log_error "Arquitectura $(uname -m) sin binario oficial de jq"; return 1 ;;
    esac
    asset="jq-linux-$arch"; base="${JANUS_JQ_BASE:-https://github.com/jqlang/jq/releases/download/jq-$JANUS_JQ_VERSION}"
    tmp="$(mktemp -d)"
    log_info "Descargando $asset (jq $JANUS_JQ_VERSION) desde GitHub"
    # Sumas SHA-256 oficiales de jq 1.7.1 fijadas aquí (no se fían de un fichero descargado
    # del mismo sitio que el binario). Otra versión (JANUS_JQ_VERSION) usa su sha256sum.txt.
    local -A sums=(
        [jq-linux-amd64]=5942c9b0934e510ee61eb3e30273f1b3fe2590df93933a93d7c58b81d19c8ff5
        [jq-linux-arm64]=4dd2d8a0661df0b22f1bb9a1f9830f06b6f3b8f7d91211a1ef5d7c4f06a8b4a5
        [jq-linux-armhf]=46d18f115cca638efed22b90342d52a84a25ab1bef570551d3a16f7eb065c298
        [jq-linux-i386]=bc473fd4b385789e9ce3d02a4c8df74dc988a34b20fe4e1a80da997eb360b599
    )
    local want=""
    [[ "$JANUS_JQ_VERSION" == 1.7.1 && -z "${JANUS_JQ_BASE:-}" ]] && want="${sums[$asset]:-}"
    if ! curl -fsSL --max-time 60 -o "$tmp/$asset" "$base/$asset"; then
        log_error "No se pudo descargar jq (¿sin salida a github.com?)"; rm -rf -- "$tmp"; return 1
    fi
    if [[ -z "$want" ]]; then
        log_warn "jq $JANUS_JQ_VERSION: sin suma fijada en Janus, se usa la publicada junto al binario"
        curl -fsSL --max-time 30 -o "$tmp/sha256sum.txt" "$base/sha256sum.txt" 2>/dev/null \
            && want="$(grep -E "[[:space:]]\*?$asset\$" "$tmp/sha256sum.txt" | awk '{print $1}')"
    fi
    if [[ -z "$want" || "$(sha256sum "$tmp/$asset" | awk '{print $1}')" != "$want" ]]; then
        log_error "La suma SHA-256 de jq no coincide: no lo instalo"; rm -rf -- "$tmp"; return 1
    fi
    mkdir -p "$JANUS_BIN_DIR" && install -m 755 "$tmp/$asset" "$JANUS_BIN_DIR/jq"
    rm -rf -- "$tmp"
    hash -r
    if [[ "$(_jq_try "$JANUS_BIN_DIR/jq")" == ok ]]; then
        log_ok "jq $JANUS_JQ_VERSION instalado en $JANUS_BIN_DIR/jq (solo lo usa Janus)"
    else
        log_error "El jq descargado no funciona en este sistema"; return 1
    fi
}

# -----------------------------------------------------------------------------
#  WhatsMyName: base de datos de sitios para buscar usuarios (se descarga y se
#  refresca cada 7 días; sin red se usa la copia anterior).
# -----------------------------------------------------------------------------
JANUS_WMN_URL="${JANUS_WMN_URL:-https://raw.githubusercontent.com/WebBreacher/WhatsMyName/main/wmn-data.json}"
wmn_file() { printf '%s' "$JANUS_DATA_DIR/wmn-data.json"; }

# wmn_dataset [--force] -> imprime la ruta del fichero si está disponible
wmn_dataset() {
    local f tmp age=999999; f="$(wmn_file)"
    [[ -s "$f" ]] && age=$(( $(now_epoch) - $(stat -c %Y "$f") ))
    if [[ "${1:-}" == --force ]] || (( age > 604800 )); then
        tmp="$(mktemp "$JANUS_DATA_DIR/.wmn.XXXXXX")"
        if JANUS_USE_CACHE=0 http_get "$JANUS_WMN_URL" >"$tmp" 2>/dev/null && jq -e --argjson m "$( [[ -n "${JANUS_MOCK_DIR:-}" ]] && echo 0 || echo 100)" '.sites | length > $m' "$tmp" >/dev/null 2>&1; then
            mv -f "$tmp" "$f"
        else
            rm -f "$tmp"
        fi
    fi
    [[ -s "$f" ]] && printf '%s' "$f"
}

# Estado de las herramientas que dan más alcance a Janus
deps_power() {
    ui_section "Herramientas de mayor alcance"
    local rows=() st n
    if [[ -x "$JANUS_VENV/bin/python" ]] && "$JANUS_VENV/bin/python" -c 'import phonenumbers' 2>/dev/null; then
        st="${C_GRN}✔ instalada${C_RST}"; else st="${C_RED}✘ falta (janus deps python)${C_RST}"; fi
    rows+=("phonenumbers|teléfonos: país, zona, operador, tipo de línea|$st")
    if [[ -s "$(wmn_file)" ]]; then
        n="$(jq '.sites | length' "$(wmn_file)" 2>/dev/null)"
        st="${C_GRN}✔ $n sitios ($(date -r "$(wmn_file)" +%d/%m/%Y))${C_RST}"
    else st="${C_YEL}○ se descarga en la 1ª búsqueda (o: janus deps wmn)${C_RST}"; fi
    rows+=("WhatsMyName|usuarios en 600+ sitios (base comunitaria)|$st")
    if [[ -n "$(dep_bin maigret)" ]]; then st="${C_GRN}✔ instalada${C_RST}"; else st="${C_YEL}○ falta (janus deps python)${C_RST}"; fi
    rows+=("maigret|usuarios en 3000+ sitios y datos del perfil|$st")
    if [[ -n "$(dep_bin sherlock)" ]]; then st="${C_GRN}✔ instalada${C_RST}"; else st="${C_YEL}○ falta (sudo apt install sherlock)${C_RST}"; fi
    rows+=("sherlock|usuarios en 400+ redes|$st")
    if [[ -n "$(dep_bin holehe)" ]]; then st="${C_GRN}✔ instalada${C_RST}"; else st="${C_YEL}○ falta (janus deps python)${C_RST}"; fi
    rows+=("holehe|servicios donde un email está registrado (modo activo)|$st")
    if [[ -x "$JANUS_VENV/bin/python" ]] && "$JANUS_VENV/bin/python" -c 'import PIL' 2>/dev/null; then
        st="${C_GRN}✔ instalada${C_RST}"; else st="${C_YEL}○ falta (janus deps python)${C_RST}"; fi
    rows+=("Pillow|misma foto de perfil aunque esté redimensionada|$st")
    if [[ -x "$JANUS_VENV/bin/python" ]] && "$JANUS_VENV/bin/python" -c 'import curl_cffi' 2>/dev/null; then
        st="${C_GRN}✔ instalada${C_RST}"; (( ${JANUS_CFFI:-1} )) || st="${C_YEL}○ desactivada (JANUS_CFFI=0)${C_RST}"
    else st="${C_YEL}○ falta (janus deps python)${C_RST}"; fi
    rows+=("curl_cffi|2º intento en webs con antibots (huella de Chrome)|$st")
    ui_table "HERRAMIENTA|PARA QUÉ|ESTADO" "${rows[@]}"
}
