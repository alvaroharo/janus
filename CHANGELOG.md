# Cambios

## 2.5.3 — 2026-12-05

Primera versión pública.

- Investigación de **teléfonos, emails y nombres de usuario** con una ficha en pantalla.
- Usuarios: lista propia, WhatsMyName, sherlock y maigret en paralelo y sin duplicados, con prueba
  de control contra falsos positivos, datos de cada perfil, perfiles de la misma persona y
  usuarios enlazados desde las bios (`-R`).
- Filtraciones (HIBP, LeakCheck, IntelX), Gravatar, GitHub, validación de email y comprobaciones
  activas opcionales (holehe y SMTP).
- Teléfonos: formatos, país, operador y tipo de línea; enlaces de mensajería y de presencia pública.
- `janus clave`: comprueba si una contraseña está filtrada sin que salga del equipo (k-anonimato).
- La ficha distingue «no aparece» de «no se pudo comprobar».
- Tor y proxy en todas las herramientas; API keys fuera de `ps` y de los logs; datos solo para tu
  usuario.
- Segundo intento opcional con curl_cffi en webs con antibots.
- Menú, ayuda y barra de progreso que se adaptan al ancho de la terminal; historial de búsquedas.
