#!/usr/bin/env bash
# =============================================================================
#  Janus - instalador para Kali Linux / Debian
#  Uso:
#    sudo ./install.sh              instala en /opt/janus + comando 'janus'
#    ./install.sh --user            instala en ~/.local (sin root)
#    sudo ./install.sh --uninstall  desinstala (conserva tus casos y config)
#    ./install.sh --deps-only       solo dependencias
# =============================================================================
set -euo pipefail

SRC="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
MODE="system"; ACTION="install"
for a in "$@"; do
    case "$a" in
        --user)       MODE="user" ;;
        --uninstall)  ACTION="uninstall" ;;
        --deps-only)  ACTION="deps" ;;
        -h|--help)    sed -n '2,10p' "$0"; exit 0 ;;
        *) echo "Opción desconocida: $a" >&2; exit 1 ;;
    esac
done

if [[ "$MODE" == system ]]; then
    PREFIX="/opt/janus"; BIN="/usr/local/bin/janus"
    COMP="/etc/bash_completion.d/janus"
    (( EUID == 0 )) || { echo "Modo sistema: ejecuta con sudo (o usa --user)" >&2; exit 1; }
else
    PREFIX="$HOME/.local/share/janus-app"; BIN="$HOME/.local/bin/janus"
    COMP="$HOME/.local/share/bash-completion/completions/janus"
fi

G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[1m'; R=$'\e[0m'
ok()   { printf '%s[+]%s %s\n' "$G$B" "$R" "$*"; }
info() { printf '%s[*]%s %s\n' "$B" "$R" "$*"; }
warn() { printf '%s[!]%s %s\n' "$Y$B" "$R" "$*"; }

# Usuario real (para crear el venv en su HOME aunque se use sudo)
REAL_USER="${SUDO_USER:-${USER:-$(id -un)}}"
# Lee de la terminal si existe (para las preguntas), si no, sin interacción
with_tty() { if { : </dev/tty; } 2>/dev/null; then "$@" </dev/tty; else "$@" </dev/null; fi; }
run_as_user() { if [[ -n "${SUDO_USER:-}" ]]; then sudo -u "$SUDO_USER" -H "$@"; else "$@"; fi; }

if [[ "$ACTION" == uninstall ]]; then
    rm -f "$BIN" "$COMP"
    [[ -d "$PREFIX" && "$PREFIX" == */janus* ]] && rm -rf -- "$PREFIX"
    ok "Janus desinstalado. Tus datos siguen en ~/.config/janus y ~/.local/share/janus"
    exit 0
fi

if [[ "$ACTION" == install ]]; then
    info "Instalando Janus en $PREFIX"
    mkdir -p "$PREFIX" "$(dirname "$BIN")"
    # Copia limpia (rsync si está, si no cp)
    if command -v rsync >/dev/null; then
        rsync -a --delete --exclude '.git' --exclude '.github' --exclude 'tests/tmp' "$SRC/" "$PREFIX/"
    else
        rm -rf -- "${PREFIX:?}/"* "${PREFIX:?}/".[!.]*; cp -a "$SRC/." "$PREFIX/"
        rm -rf -- "${PREFIX:?}/.git" "${PREFIX:?}/.github"     # lo del repositorio no hace falta instalado
    fi
    chmod +x "$PREFIX/janus.sh" "$PREFIX/install.sh"
    find "$PREFIX/modules" "$PREFIX/lib" -name '*.sh' -exec chmod 644 {} +
    ln -sf "$PREFIX/janus.sh" "$BIN"
    ok "Comando instalado: $BIN"

    mkdir -p "$(dirname "$COMP")"
    cp "$PREFIX/data/janus.bash-completion" "$COMP" && ok "Autocompletado instalado ($COMP)"

    # zsh (Parrot, Kali con zsh, entornos personalizados): autocompletado vía bashcompinit
    USER_SHELL="$(getent passwd "${SUDO_USER:-${USER:-$(id -un)}}" 2>/dev/null | cut -d: -f7)"
    if [[ "${USER_SHELL:-$SHELL}" == *zsh ]]; then
        info "Tu shell es zsh. Para el autocompletado añade esta línea a tu ~/.zshrc:"
        printf '      source %s/data/janus.zsh-completion\n' "$PREFIX"
    fi

    if [[ "$MODE" == user ]] && [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
        warn "Añade ~/.local/bin a tu PATH:  echo 'export PATH=\$HOME/.local/bin:\$PATH' >> ~/.$( [[ "${USER_SHELL:-$SHELL}" == *zsh ]] && echo zshrc || echo bashrc)"
    fi
fi

info "Instalando dependencias"
if [[ "$ACTION" == deps ]]; then JANUS_BIN="$SRC/janus.sh"; else JANUS_BIN="$BIN"; fi
# Paquetes APT con privilegios; el venv de Python como el usuario real (en su HOME)
if (( EUID == 0 )); then
    TMPH="$(mktemp -d)"
    with_tty env JANUS_HOME="$TMPH" JANUS_LOG_HINT="~/.local/share/janus/logs" "$JANUS_BIN" deps install --no-python --no-jq || warn "Revisa las dependencias APT"
    # Conserva los logs de APT en la carpeta del usuario real
    USER_LOGS="$(run_as_user sh -c 'echo "${XDG_DATA_HOME:-$HOME/.local/share}/janus/logs"')"
    run_as_user mkdir -p "$USER_LOGS" && cp "$TMPH"/data/logs/apt-*.log "$USER_LOGS"/ 2>/dev/null \
        && chown "${SUDO_USER:-root}" "$USER_LOGS"/apt-*.log 2>/dev/null
    rm -rf -- "$TMPH"
else
    with_tty "$JANUS_BIN" deps install --no-python || warn "Revisa las dependencias APT"
fi
# jq: si APT no pudo instalarlo, binario oficial verificado en la carpeta del usuario
with_tty run_as_user "$JANUS_BIN" deps jq --if-missing || warn "jq sigue sin estar disponible: janus deps jq"
with_tty run_as_user "$JANUS_BIN" deps python || warn "Revisa el entorno Python"

ok "Listo. Prueba:  ${B}janus help${R}   ·   ${B}janus${R} (menú)   ·   ${B}janus deps check${R}"
info "Usuario: $REAL_USER · datos en ~/.local/share/janus · config en ~/.config/janus"
