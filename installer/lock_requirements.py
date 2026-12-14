"""Génère les fichiers de dépendances verrouillés du moteur.

Pour chaque plateforme, `requirements.txt` (ce qu'on veut) devient `requirements.lock.txt`
(versions exactes de toutes les dépendances, directes et transitives, avec leurs empreintes
SHA-256). L'app installe uniquement ce fichier, avec `uv pip install --require-hashes`.

Usage (depuis la racine du dépôt) :
    python installer/lock_requirements.py
    python installer/lock_requirements.py --constraints-from engine/.venv/Scripts/python.exe

`--constraints-from` reprend les versions d'un environnement déjà testé (par défaut le .venv
Windows du moteur, s'il existe) pour que le fichier verrouillé corresponde à ce qui tourne
vraiment. Sans lui, uv prend les dernières versions compatibles publiées ce jour-là.

À relancer après chaque changement d'un requirements.txt, puis commiter les .lock.txt.
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PYTHON_VERSION = "3.12"

TARGETS = [
    # (fichier d'entrée, plateforme uv, paquets à ne pas contraindre)
    ("engine/requirements.txt", "x86_64-pc-windows-msvc", ()),
    ("engine/macos/requirements.txt", "aarch64-apple-darwin", ()),
    # numpy < 2.2 est imposé sous Linux : la version Windows ne doit pas le contraindre.
    ("engine/linux/requirements.txt", "x86_64-unknown-linux-gnu", ("numpy",)),
]


def _uv() -> str:
    uv = shutil.which("uv")
    if not uv:
        sys.exit("uv introuvable : installe-le (https://docs.astral.sh/uv/).")
    return uv


def _frozen(uv: str, python: Path) -> list[str]:
    out = subprocess.run([uv, "pip", "freeze", "-p", str(python)], capture_output=True, text=True, check=True).stdout
    return [line.strip() for line in out.splitlines() if "==" in line and not line.startswith(("-e", "#"))]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--constraints-from", type=Path, default=ROOT / "engine" / ".venv" / "Scripts" / "python.exe")
    parser.add_argument("--no-constraints", action="store_true", help="prendre les dernières versions publiées")
    args = parser.parse_args()

    uv = _uv()
    pins: list[str] = []
    if not args.no_constraints and args.constraints_from.exists():
        pins = _frozen(uv, args.constraints_from)
        print(f"Contraintes : {len(pins)} versions reprises de {args.constraints_from}")
    elif not args.no_constraints:
        print(f"Pas d'environnement testé trouvé ({args.constraints_from}) : dernières versions publiées.")

    with tempfile.TemporaryDirectory() as tmp:
        for rel, platform, unpinned in TARGETS:
            src = ROOT / rel
            dst = src.with_name("requirements.lock.txt")
            cmd = [
                uv, "pip", "compile", str(src),
                "--generate-hashes",
                "--python-version", PYTHON_VERSION,
                "--python-platform", platform,
                "--no-config",
                "--quiet",
                "--no-annotate",
                "--custom-compile-command", "python installer/lock_requirements.py",
                "-o", str(dst),
            ]
            if pins:
                constraints = Path(tmp) / f"c-{platform}.txt"
                keep = [p for p in pins if p.split("==", 1)[0].lower().replace("_", "-") not in unpinned]
                constraints.write_text("\n".join(keep) + "\n", encoding="utf-8")
                cmd += ["-c", str(constraints)]
            subprocess.run(cmd, check=True, cwd=ROOT)
            count = sum(1 for line in dst.read_text(encoding="utf-8").splitlines() if line[:1].isalnum())
            print(f"  {dst.relative_to(ROOT)} : {count} paquets ({platform})")


if __name__ == "__main__":
    main()
