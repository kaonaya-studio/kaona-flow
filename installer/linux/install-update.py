#!/usr/bin/python3 -I
"""Installs a Kaona Flow update .deb as root, only after checking it again.

Installed by the .deb as /usr/lib/kaona-speech/install-update (root:root 0755), next to a copy of
engine/update_signature.py, and started by the engine through polkit:

    pkexec /usr/lib/kaona-speech/install-update <file.deb> <signature hex> <version> [v2|v3]

The last argument says which signature the engine checked (v2 by default; v3 binds the
platform, which the helper reads from dpkg, never from its caller). The helper applies the same
transition rule as the engine (update_signature.verify_update_signatures, MIN_SIGNATURE_VERSION).

Why: the engine downloads and verifies the update in ~/.local/share/kaona-speech/updates, a folder
of the user's account. Any program of that account can swap the file between that check and the
install, and dpkg would then run the swapped package's maintainer scripts as root. So this helper
never lets dpkg read a file the user can write:

  1. it opens the .deb once (no symlink, regular file only, size capped) and copies it from that
     file descriptor into a fresh 0700 folder of its own under /var/lib/kaona-speech;
  2. it computes the SHA-256 of the copy and checks the publisher's Ed25519 signature of
     (version, SHA-256) with the key compiled into update_signature.py;
  3. it checks the copy's control fields: package "kaona-speech", version equal to the signed one
     and strictly newer than the installed one, architecture of this machine;
  4. only then it runs dpkg -i on the copy, and deletes the copy whatever happens.

Everything fails closed: any doubt, no install. Python 3 standard library only (system python3,
run isolated with -I so no environment variable or user folder can inject code). The signature
code is loaded by absolute path from the helper's own root-owned folder, never from the engine
(which runs from the user's account).
"""

from __future__ import annotations

import hashlib
import importlib.util
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from typing import Callable, List, Optional, Sequence

HELPER_DIR = "/usr/lib/kaona-speech"
SIGNATURE_MODULE = HELPER_DIR + "/update_signature.py"
WORK_PARENT = "/var/lib/kaona-speech"
PACKAGE_NAME = "kaona-speech"
MAX_DEB_BYTES = 1024 * 1024 * 1024  # 1 GiB; a release is about 125 MB

DPKG = "/usr/bin/dpkg"
DPKG_DEB = "/usr/bin/dpkg-deb"
DPKG_QUERY = "/usr/bin/dpkg-query"
SAFE_ENV = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8"}

_VERSION_RE = re.compile(r"^\d{1,6}\.\d{1,6}\.\d{1,6}$")
_SIG_RE = re.compile(r"^[a-f0-9]{128}$")

# Runs a command, returns (exit code, stdout). Injected by the tests, which run without root.
Runner = Callable[[Sequence[str]], "tuple[int, str]"]


class Refused(Exception):
    """The update is refused; the message is shown to the user (stderr, polkit dialog log)."""


def _run(cmd: Sequence[str]) -> "tuple[int, str]":
    proc = subprocess.run(
        list(cmd), env=SAFE_ENV, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, close_fds=True, timeout=1800, check=False,
    )
    return proc.returncode, proc.stdout.decode("utf-8", "replace")


def _check_root_owned(path: str, *, want_dir: bool) -> None:
    """The path must be root's, not a symlink, and writable by nobody else."""
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode):
        raise Refused(f"{path} est un lien symbolique.")
    if want_dir and not stat.S_ISDIR(st.st_mode):
        raise Refused(f"{path} n'est pas un dossier.")
    if not want_dir and not stat.S_ISREG(st.st_mode):
        raise Refused(f"{path} n'est pas un fichier ordinaire.")
    if st.st_uid != 0 or st.st_mode & (stat.S_IWGRP | stat.S_IWOTH):
        raise Refused(f"{path} n'appartient pas à root ou est modifiable par d'autres comptes.")


def load_signature_module(path: str = SIGNATURE_MODULE, *, check_owner: bool = True):
    if check_owner:
        _check_root_owned(os.path.dirname(path), want_dir=True)
        _check_root_owned(path, want_dir=False)
    spec = importlib.util.spec_from_file_location("kaona_update_signature", path)
    if spec is None or spec.loader is None:
        raise Refused("Code de vérification de signature introuvable.")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_work_dir(parent: str = WORK_PARENT, *, check_owner: bool = True) -> str:
    """A fresh 0700 folder only root can write to (/var/lib is root's)."""
    os.makedirs(parent, mode=0o700, exist_ok=True)
    if check_owner:
        _check_root_owned(parent, want_dir=True)
    return tempfile.mkdtemp(prefix="install-update-", dir=parent)


def copy_once(src: str, work_dir: str, max_bytes: int = MAX_DEB_BYTES) -> str:
    """Opens src a single time (refusing a symlink) and copies it from that descriptor.

    What dpkg later reads is this copy, in a folder the user cannot write: swapping src after
    this point changes nothing."""
    if not src.endswith(".deb") or not os.path.isabs(src):
        raise Refused("Chemin de paquet invalide (absolu, .deb attendu).")
    if os.path.islink(src):
        raise Refused("Le paquet est un lien symbolique : refusé.")
    # O_NONBLOCK: a FIFO named *.deb must not hang the helper; no effect on a regular file.
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_BINARY", 0)
    try:
        fd = os.open(src, flags)
    except OSError as err:
        raise Refused(f"Paquet illisible ou lien symbolique ({err.strerror}).") from err
    dest = os.path.join(work_dir, "update.deb")
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise Refused("Le paquet n'est pas un fichier ordinaire.")
        if st.st_size <= 0 or st.st_size > max_bytes:
            raise Refused("Taille du paquet hors limites.")
        out_flags = (
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
            | getattr(os, "O_BINARY", 0)
        )
        out = os.open(dest, out_flags, 0o600)
        copied = 0
        try:
            while True:
                chunk = os.read(fd, 1024 * 1024)
                if not chunk:
                    break
                copied += len(chunk)
                if copied > max_bytes:
                    raise Refused("Taille du paquet hors limites.")
                view = memoryview(chunk)
                while view:
                    view = view[os.write(out, view):]
        finally:
            os.close(out)
    finally:
        os.close(fd)
    return dest


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def check_package(copy: str, version: str, run: Runner) -> None:
    """Control fields of the copy, and the installed version."""
    code, out = run([DPKG_DEB, "-f", copy, "Package", "Version", "Architecture"])
    if code != 0:
        raise Refused("Paquet Debian illisible.")
    fields = {}
    for line in out.splitlines():
        if ":" in line:
            key, _, value = line.partition(":")
            fields[key.strip()] = value.strip()
    if fields.get("Package") != PACKAGE_NAME:
        raise Refused(f"Paquet inattendu ({fields.get('Package')!r}).")
    if fields.get("Version") != version:
        raise Refused(f"Version du paquet ({fields.get('Version')!r}) différente de la version signée ({version}).")
    code, arch = run([DPKG, "--print-architecture"])
    if code != 0 or fields.get("Architecture") != arch.strip():
        raise Refused(f"Architecture du paquet ({fields.get('Architecture')!r}) différente de celle de la machine.")
    code, installed = run([DPKG_QUERY, "-W", "-f=${Version}", PACKAGE_NAME])
    installed = installed.strip()
    if code != 0 or not installed:
        raise Refused("Version installée de Kaona Flow introuvable.")
    code, _ = run([DPKG, "--compare-versions", version, "gt", installed])
    if code != 0:
        raise Refused(f"La version {version} n'est pas plus récente que la version installée ({installed}).")


# dpkg architecture -> platform named in a v3 signature (update_signature.UPDATE_PLATFORMS).
_DEB_ARCH_PLATFORM = {"amd64": "linux-x86_64", "arm64": "linux-aarch64"}
_SIGNATURE_FORMATS = {"v2": 2, "v3": 3}


def machine_platform(run: Runner) -> str:
    """This machine's platform, from dpkg itself: never taken from the (user-side) caller."""
    code, arch = run([DPKG, "--print-architecture"])
    platform = _DEB_ARCH_PLATFORM.get(arch.strip()) if code == 0 else None
    if not platform:
        raise Refused(f"Architecture non prise en charge ({arch.strip()!r}).")
    return platform


def check_signature(sig_mod, signature_format: str, platform: str, version: str, digest: str, signature_hex: str) -> None:
    """The same v2/v3 transition rule as the engine (verify_update_signatures).

    v3 binds the platform, computed here. v2 only passes while the shipped
    MIN_SIGNATURE_VERSION still allows it."""
    wanted = _SIGNATURE_FORMATS.get(signature_format)
    if wanted is None:
        raise Refused("Format de signature inconnu.")
    passed = sig_mod.verify_update_signatures(
        platform, version, digest,
        signature_hex if wanted == 3 else None,
        signature_hex if wanted == 2 else None,
    )
    if passed != wanted:
        raise Refused("Signature de l'éditeur invalide pour ce fichier : mise à jour refusée.")


def install(
    deb_path: str, signature_hex: str, version: str, signature_format: str = "v2", *,
    run: Runner = _run, signature_module=None, work_parent: str = WORK_PARENT,
    check_owner: bool = True,
) -> None:
    """Raises Refused on any doubt; installs only a copy whose signature checks out."""
    signature_hex = str(signature_hex or "").strip().lower()
    if not _VERSION_RE.match(str(version or "")):
        raise Refused("Version invalide.")
    if not _SIG_RE.match(signature_hex):
        raise Refused("Signature invalide (128 caractères hexadécimaux attendus).")
    if signature_format not in _SIGNATURE_FORMATS:
        raise Refused("Format de signature inconnu.")
    sig_mod = signature_module or load_signature_module(check_owner=check_owner)
    platform = machine_platform(run)
    work_dir = make_work_dir(work_parent, check_owner=check_owner)
    try:
        copy = copy_once(deb_path, work_dir)
        digest = sha256_of(copy)
        check_signature(sig_mod, signature_format, platform, version, digest, signature_hex)
        check_package(copy, version, run)
        code, _ = run([DPKG, "-i", copy])
        if code != 0:
            raise Refused(f"dpkg a échoué (code {code}).")
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


def main(argv: Optional[List[str]] = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) not in (3, 4):
        print("usage: install-update <fichier.deb> <signature hex> <version> [v2|v3]", file=sys.stderr)
        return 2
    if os.geteuid() != 0:
        print("install-update doit être lancé par pkexec (root).", file=sys.stderr)
        return 2
    os.umask(0o077)
    try:
        install(args[0], args[1], args[2], args[3] if len(args) == 4 else "v2")
    except Refused as err:
        print(f"Kaona Flow : mise à jour refusée. {err}", file=sys.stderr)
        return 1
    except Exception as err:  # fail closed, never a traceback with paths to the dialog
        print(f"Kaona Flow : mise à jour refusée ({type(err).__name__}).", file=sys.stderr)
        return 1
    print("Kaona Flow : mise à jour installée.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
