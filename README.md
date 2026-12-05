# Janus — investigación OSINT de personas

[![Pruebas](https://github.com/alvaroharo/janus/actions/workflows/tests.yml/badge.svg)](https://github.com/alvaroharo/janus/actions/workflows/tests.yml)
[![Licencia: MIT](https://img.shields.io/badge/licencia-MIT-blue.svg)](LICENSE)

Herramienta de terminal para investigar **un teléfono, un email o un nombre de usuario** a partir de
fuentes abiertas y ver el resultado en una ficha en pantalla. Bash como núcleo y Python solo para
analizar teléfonos (`phonenumbers`), leer perfiles y dibujar la ficha.

## Capturas

<p align="center">
  <img src="docs/img/menu.png" alt="Menú principal" width="48%">
  <img src="docs/img/ajustes.png" alt="Ajustes" width="48%">
</p>
<p align="center">
  <img src="docs/img/diagnostico.png" alt="Diagnóstico" width="48%">
  <img src="docs/img/ayuda.png" alt="Ayuda (janus -h)" width="48%">
</p>

## Requisitos

- **Debian o derivadas:** Kali, Parrot, Debian 10+, Ubuntu 18.04+ y Linux Mint (también en WSL2).
  El instalador usa `apt`; en otras distros habría que instalar las dependencias a mano.
- bash 4.4+, Python 3.9+, curl, dig, gawk y flock. El instalador se encarga de todo.
- Opcional: sherlock, maigret, holehe, Tor/torsocks, Pillow y curl_cffi (`janus deps check`).

## Instalación

```bash
git clone https://github.com/alvaroharo/janus.git
cd janus
sudo ./install.sh        # comando `janus`, autocompletado (bash/zsh) y dependencias
janus doctor             # diagnóstico
./tests/smoke.sh         # 73 pruebas sin red (respuestas simuladas)
```

Para actualizar: `git pull && sudo ./install.sh`. Para desinstalar: `sudo ./install.sh --uninstall`
(tus búsquedas y tu configuración se conservan).

## Uso

```bash
janus                          # menú
janus +44 7700 900123          # teléfono (sin prefijo usa JANUS_PHONE_REGION, por defecto ES)
janus nombre@example.com       # email
janus johndoe                  # nombre de usuario
janus -R johndoe               # + usuarios enlazados en sus bios (1 salto)
janus -A nombre@example.com    # + comprobaciones activas (holehe y verificación SMTP)
janus buscar -i lista.txt      # varios objetivos
janus historial                # búsquedas anteriores
janus ver 3                    # volver a ver la ficha nº 3
janus dorks 3                  # enlaces de Google/Bing preparados para esa búsqueda
janus clave                    # ¿está filtrada tu contraseña? (se pide oculta, nunca sale del equipo)
janus --tor johndoe            # todo por Tor (DNS incluido, sin fugas)
janus -X johndoe               # usuarios en modo exhaustivo (maigret en todos sus sitios)
janus -h                       # ayuda completa
```

## Qué busca

| Objetivo | Módulos |
|---|---|
| **Teléfono** | Validez, formatos, país, zona, operador original, tipo de línea, zona horaria · NumVerify (clave) · filtraciones (LeakCheck/IntelX con clave) · enlaces de mensajería (WhatsApp, Telegram, Signal, Viber) · presencia pública: Google, negocios en Google Maps y directorios de quién llama del país (Tellows, ListaSpam) · búsquedas en buscadores con todos los formatos del número |
| **Email** | Validación (MX, desechable, alias/relay, gratuito, cuenta de rol, proveedor, formato) · filtraciones (HIBP, LeakCheck, IntelX) · Gravatar · perfiles con el mismo usuario · GitHub (con token) · búsquedas · *activo:* holehe (servicios donde está registrado) y verificación SMTP |
| **Usuario** | 54 comprobaciones propias (APIs, confianza alta) + **WhatsMyName** (600+ sitios, se actualiza sola) + **sherlock** + **maigret** (3000+ sitios y datos del perfil) en paralelo y sin duplicados · prueba de control contra falsos positivos · nombre, bio y foto de cada perfil · perfiles que parecen de la misma persona · GitHub (perfil, emails de commits, claves) · filtraciones · búsquedas |

Las filtraciones nunca guardan contraseñas: solo el nombre de la brecha, la fecha y qué tipos de
datos se expusieron. Las API keys son todas opcionales: `janus config keys-info`.

## Fiabilidad

- **«No aparece» solo si se pudo comprobar.** Si una fuente falla (sin conexión, bloqueo, límite de
  peticiones, clave no válida), la ficha lo dice («no se pudo comprobar») y el módulo sale como
  **◐ incompleto**, en vez de darlo por limpio.
- **Falsos positivos:** cada perfil encontrado se repite con un usuario que no puede existir; si la
  web responde igual, baja a «quizás». Las páginas antibots o de error nunca pasan de «quizás».
- **Antibots:** si `curl_cffi` está instalado (`janus deps python`), los sitios que bloquean
  (403/429/503) y las páginas de perfil con antibots se repiten una vez con la huella TLS de
  Chrome. Solo lo bloqueado: no ralentiza lo normal. Desactívalo con `JANUS_CFFI=0`. No resuelve
  retos de JavaScript ni CAPTCHA.

## Privacidad y anonimato

- Las API keys no aparecen en la lista de procesos (`ps`) ni en los logs, y siempre van por https.
- Logs, caché y búsquedas solo los puede leer tu usuario. La caché caducada se borra sola y los logs
  de más de 30 días también (`JANUS_LOG_DAYS`).
- Con `--tor` o `--proxy` **todo** va por ahí: también holehe, sherlock y maigret. Lo que no
  puede (verificación SMTP, o holehe con Tor sin `torsocks`) se omite en vez de salir por tu
  conexión directa.
- Ni la base de WhatsMyName ni una web pueden hacer que Janus pida direcciones de tu red interna.

## Datos

Todo se guarda en `~/.local/share/janus/cases/investigaciones/runs/<fecha>_<objetivo>/` y el log en
`~/.local/share/janus/logs/`. La configuración y las API keys están en `~/.config/janus/`.
`janus -v …` muestra la salida completa de cada módulo.

## Aviso legal y uso responsable

Janus consulta **solo fuentes abiertas** y servicios a los que tú das acceso con tus propias claves.
Está pensada para investigaciones **autorizadas** y para revisar **tu propia exposición**.

- Eres responsable de cumplir la legislación que te aplique (en la UE, el RGPD y la normativa de
  protección de datos) y de tener una base legal o el consentimiento para investigar a alguien.
- No la uses para acosar, vigilar, extorsionar ni exponer a nadie.
- Las comprobaciones activas (`-A`: holehe y SMTP) contactan con los servicios, y el segundo
  intento con curl_cffi imita a un navegador. Ambas cosas pueden ir contra las condiciones de uso
  de algunas webs.
- El software se ofrece «tal cual», sin garantías, y el autor no se hace responsable del mal uso
  (ver [LICENSE](LICENSE)).

## Créditos

Janus se apoya en el trabajo de otros proyectos y servicios:

- [WhatsMyName](https://github.com/WebBreacher/WhatsMyName): base comunitaria de sitios para buscar
  usuarios (licencia CC BY-SA 4.0). Se descarga al usarla; no se incluye en este repositorio.
- [sherlock](https://github.com/sherlock-project/sherlock), [maigret](https://github.com/soxoj/maigret)
  y [holehe](https://github.com/megadose/holehe): se ejecutan si están instalados.
- [phonenumbers](https://github.com/daviddrysdale/python-phonenumbers) (libphonenumber de Google),
  [curl_cffi](https://github.com/lexiforest/curl_cffi), [Pillow](https://python-pillow.org) y
  [jq](https://jqlang.github.io/jq/).
- Servicios: [Have I Been Pwned](https://haveibeenpwned.com) (incluida la API gratuita de Pwned
  Passwords), [LeakCheck](https://leakcheck.io), [Intelligence X](https://intelx.io),
  [GitHub](https://docs.github.com/rest), [Gravatar](https://gravatar.com) y NumVerify.

La lista de dominios de email desechables (`data/disposable_domains.txt`) es propia de este proyecto.

## Licencia

[MIT](LICENSE)
