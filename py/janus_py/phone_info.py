"""Información de un número de teléfono (usa phonenumbers si está instalado).

Uso: python -m janus_py.phone_info <número> [región_por_defecto]   -> JSON por stdout
La región (ES, MX, AR, US...) se usa para números sin prefijo internacional.
"""
from __future__ import annotations

import json
import os
import sys


def info(number: str, region: str | None) -> dict:
    region = (region or os.environ.get("JANUS_PHONE_REGION") or "ES").upper()
    try:
        import phonenumbers
        from phonenumbers import carrier, geocoder, timezone
    except ImportError:
        digits = "".join(c for c in number if c.isdigit())
        guess = "+" + digits if number.strip().startswith("+") else digits
        return {"e164_guess": guess, "note": "falta la librería phonenumbers (janus deps python)"}

    p = phonenumbers.parse(number, None if number.strip().startswith("+") else region)
    types = {v: k for k, v in vars(phonenumbers.PhoneNumberType).items() if not k.startswith("_")}
    es = {"MOBILE": "móvil", "FIXED_LINE": "fijo", "FIXED_LINE_OR_MOBILE": "fijo o móvil", "VOIP": "VoIP",
          "TOLL_FREE": "gratuito", "PREMIUM_RATE": "tarificación especial", "SHARED_COST": "coste compartido",
          "PERSONAL_NUMBER": "número personal", "PAGER": "busca", "UAN": "número corporativo", "VOICEMAIL": "buzón de voz",
          "UNKNOWN": "desconocido"}
    lt = types.get(phonenumbers.number_type(p), "UNKNOWN")
    F = phonenumbers.PhoneNumberFormat
    return {
        "valid": phonenumbers.is_valid_number(p),
        "possible": phonenumbers.is_possible_number(p),
        "e164": phonenumbers.format_number(p, F.E164),
        "international": phonenumbers.format_number(p, F.INTERNATIONAL),
        "national": phonenumbers.format_number(p, F.NATIONAL),
        "rfc3966": phonenumbers.format_number(p, F.RFC3966),
        "national_digits": str(p.national_number),
        "country_code": p.country_code,
        "region": phonenumbers.region_code_for_number(p),
        "location": geocoder.description_for_number(p, "es"),
        "country_name": geocoder.country_name_for_number(p, "es"),
        "carrier": carrier.name_for_number(p, "es"),
        "line_type": lt,
        "line_type_es": es.get(lt, lt),
        "timezones": list(timezone.time_zones_for_number(p)),
        "default_region_used": None if number.strip().startswith("+") else region,
    }


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(1)
    try:
        print(json.dumps(info(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else None), ensure_ascii=False))
    except Exception as exc:
        print(json.dumps({"error": str(exc)}, ensure_ascii=False))
        sys.exit(1)
