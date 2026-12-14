"""
Lecture stricte d'un entier écrit en chiffres ASCII.

`str.isdigit()` accepte aussi les chiffres Unicode (« ² », « ١٢ », « １２ ») : selon le caractère,
`int()` les convertit en silence ou lève ValueError, et `hmac.compare_digest` lève TypeError sur
une chaîne non ASCII. Les compteurs, index, horodatages et tailles lus sur le réseau ou dans la
sortie d'un outil passent donc par ici : uniquement ^[0-9]{1,12}$, rien d'autre.
"""

from __future__ import annotations

import re
from typing import Optional

ASCII_UINT_RE = re.compile(r"^[0-9]{1,12}$")


def is_ascii_uint(text: object) -> bool:
    """Vrai seulement pour 1 à 12 chiffres ASCII (pas de signe, d'espace ni de retour à la ligne)."""
    # fullmatch : `$` seul accepterait un « \n » final.
    return isinstance(text, str) and ASCII_UINT_RE.fullmatch(text) is not None


def parse_ascii_uint(text: object) -> Optional[int]:
    """L'entier écrit en 1 à 12 chiffres ASCII, sinon None."""
    return int(text) if is_ascii_uint(text) else None  # type: ignore[arg-type]


def ascii_digits(text: object) -> str:
    """Les seuls chiffres ASCII de `text`, dans l'ordre (un code saisi avec des espaces)."""
    return "".join(ch for ch in str(text or "") if "0" <= ch <= "9")
