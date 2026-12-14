"""
Kaona Speech — Complete Local Vault `.kaona-backup` Export, Password Encryption & Restore

Features:
  - Atomic live SQLite hot-backup (`sqlite3.Connection.backup`) so exports are 100% consistent
    even while Kaona Speech is running in the background.
  - Packages SQLite (`dictionary`, `snippets`, `style_profiles`, `notes`, `history`, `conferences`,
    `speaker_voiceprints`, `settings`) + `voice_clones/` + optional `audio/` (`.opus` / `.wav`).
  - Optional zero-dependency authenticated password encryption (`KAONABAK2` envelope; `KAONABAK1` still read):
      * `PBKDF2-HMAC-SHA256` (600,000 iterations stored in the header; 210,000 for v1, 64-byte split key: 256-bit `enc_key` + 256-bit `mac_key`)
      * Keyed `BLAKE2b-512` counter-mode keystream XORed at C speed via NumPy (`uint8`)
      * Encrypt-then-MAC `HMAC-SHA256` verified in constant time (`hmac.compare_digest`) prior to decryption.
  - Supports both non-destructive **Merge** (`mode="merge"`) and **Full Replace** (`mode="replace"`),
    always saving an automatic pre-restore snapshot in `%LOCALAPPDATA%\\KaonaSpeech\\backups\\`.
"""

from __future__ import annotations

import hashlib
import hmac
import io
import json
import os
import secrets
import shutil
import socket
import sqlite3
import struct
import tempfile
import time
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np

from .db import AUDIO_DIR, DATA_DIR, DB_PATH, USER_VAULT_DIR

BACKUP_MAGIC = b"KAONABAK"  # préfixe commun aux deux versions
BACKUP_MAGIC_V1 = b"KAONABAK1"
BACKUP_MAGIC_V2 = b"KAONABAK2"
ZIP_MAGIC = b"PK\x03\x04"
PBKDF2_ITERS_V1 = 210_000
# 600 000 itérations (recommandation OWASP pour PBKDF2-HMAC-SHA256). Le nombre est
# écrit dans l'en-tête v2 (et couvert par le HMAC) ; les archives v1 restent lisibles.
PBKDF2_ITERS = 600_000
PBKDF2_ITERS_MAX = 5_000_000
VOICE_CLONES_DIR = DATA_DIR / "voice_clones"
AUTO_SNAPSHOT_DIR = USER_VAULT_DIR / "backups"


def _derive_keys(password: str, salt: bytes, iterations: int = PBKDF2_ITERS) -> Tuple[bytes, bytes]:
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations, dklen=64)
    return dk[:32], dk[32:]


def _xor_blake2b_keystream(payload: bytes, enc_key: bytes, nonce: bytes) -> bytes:
    n = len(payload)
    if n == 0:
        return b""
    blocks = (n + 63) // 64
    ks_buf = bytearray(blocks * 64)
    pack_u64 = struct.Struct("<Q").pack
    for idx in range(blocks):
        ks_buf[idx * 64 : (idx + 1) * 64] = hashlib.blake2b(
            nonce + pack_u64(idx),
            key=enc_key,
            digest_size=64,
        ).digest()
    a = np.frombuffer(payload, dtype=np.uint8)
    b = np.frombuffer(memoryview(ks_buf)[:n], dtype=np.uint8)
    return np.bitwise_xor(a, b).tobytes()


def encrypt_backup_bytes(zip_bytes: bytes, password: str) -> bytes:
    if not password:
        return zip_bytes
    salt = secrets.token_bytes(16)
    nonce = secrets.token_bytes(16)
    enc_key, mac_key = _derive_keys(password, salt, PBKDF2_ITERS)
    ciphertext = _xor_blake2b_keystream(zip_bytes, enc_key, nonce)
    header_and_ct = BACKUP_MAGIC_V2 + struct.pack(">I", PBKDF2_ITERS) + salt + nonce + ciphertext
    mac = hmac.new(mac_key, header_and_ct, hashlib.sha256).digest()
    return header_and_ct + mac


def decrypt_backup_bytes(raw_bytes: bytes, password: Optional[str] = None) -> bytes:
    if raw_bytes.startswith(ZIP_MAGIC):
        return raw_bytes
    if raw_bytes.startswith(BACKUP_MAGIC_V2):
        off = len(BACKUP_MAGIC_V2) + 4
        if len(raw_bytes) < off:
            raise ValueError("Archive chiffrée .kaona-backup tronquée.")
        (iterations,) = struct.unpack(">I", raw_bytes[len(BACKUP_MAGIC_V2) : off])
        if not 100_000 <= iterations <= PBKDF2_ITERS_MAX:
            raise ValueError("Archive .kaona-backup : paramètres de chiffrement invalides.")
    elif raw_bytes.startswith(BACKUP_MAGIC_V1):
        off, iterations = len(BACKUP_MAGIC_V1), PBKDF2_ITERS_V1
    else:
        raise ValueError("Format de fichier .kaona-backup non reconnu ou corrompu.")
    if len(raw_bytes) < off + 16 + 16 + 32:
        raise ValueError("Archive chiffrée .kaona-backup tronquée.")
    if not password:
        raise PermissionError("PASSWORD_REQUIRED")

    salt = raw_bytes[off : off + 16]
    nonce = raw_bytes[off + 16 : off + 32]
    ciphertext = raw_bytes[off + 32 : -32]
    got_mac = raw_bytes[-32:]

    enc_key, mac_key = _derive_keys(password, salt, iterations)
    expected_mac = hmac.new(mac_key, raw_bytes[:-32], hashlib.sha256).digest()
    if not hmac.compare_digest(got_mac, expected_mac):
        raise PermissionError("Mot de passe incorrect ou archive altérée (échec HMAC-SHA256).")

    plain = _xor_blake2b_keystream(ciphertext, enc_key, nonce)
    if not plain.startswith(ZIP_MAGIC):
        raise ValueError("Contenu déchiffré invalide.")
    return plain


def _dir_stats(folder: Path) -> Tuple[int, int]:
    if not folder.exists():
        return 0, 0
    cnt = 0
    total = 0
    for f in folder.rglob("*"):
        if f.is_file():
            cnt += 1
            try:
                total += f.stat().st_size
            except Exception:
                pass
    return cnt, total


def get_vault_summary(db: Any) -> Dict[str, Any]:
    with db._lock:
        conn = db._connect()
        try:
            counts = {
                "dictionary": int(conn.execute("SELECT COUNT(*) FROM dictionary").fetchone()[0]),
                "snippets": int(conn.execute("SELECT COUNT(*) FROM snippets").fetchone()[0]),
                "styles": int(conn.execute("SELECT COUNT(*) FROM style_profiles").fetchone()[0]),
                "notes": int(conn.execute("SELECT COUNT(*) FROM notes").fetchone()[0]),
                "history": int(conn.execute("SELECT COUNT(*) FROM history").fetchone()[0]),
                "conferences": int(conn.execute("SELECT COUNT(*) FROM conferences").fetchone()[0]),
                "voiceprints": int(conn.execute("SELECT COUNT(*) FROM speaker_voiceprints").fetchone()[0]),
            }
        finally:
            conn.close()

    target_db = Path(getattr(db, "db_path", DB_PATH))
    db_bytes = target_db.stat().st_size if target_db.exists() else 0
    audio_cnt, audio_bytes = _dir_stats(AUDIO_DIR)
    clones_cnt, clones_bytes = _dir_stats(VOICE_CLONES_DIR)
    snaps_cnt, snaps_bytes = _dir_stats(AUTO_SNAPSHOT_DIR)
    return {
        "counts": counts,
        "db_size_mb": round(db_bytes / 1_048_576.0, 2),
        "audio_files": audio_cnt,
        "audio_size_mb": round(audio_bytes / 1_048_576.0, 2),
        "voice_clone_files": clones_cnt,
        "voice_clones_size_mb": round(clones_bytes / 1_048_576.0, 2),
        "local_snapshots": snaps_cnt,
        "local_snapshots_mb": round(snaps_bytes / 1_048_576.0, 2),
        "strict_local_only": bool(db.get_settings().get("strict_local_only", False)),
    }


def create_vault_backup(
    db: Any,
    app_version: str = "2.6.1",
    include_audio: bool = False,
    include_voice_clones: bool = True,
    password: Optional[str] = None,
) -> Tuple[bytes, str, Dict[str, Any]]:
    """
    Creates a complete `.kaona-backup` archive (optionally encrypted with `password`).
    Returns `(archive_bytes, suggested_filename, manifest_dict)`.
    """
    summary = get_vault_summary(db)
    now_utc = datetime.now(timezone.utc)
    date_tag = now_utc.strftime("%Y-%m-%d_%H%M")
    hostname = socket.gethostname().split(".")[0]

    tmp_dir = Path(tempfile.mkdtemp(prefix="kaona_bak_"))
    try:
        snap_sqlite = tmp_dir / "kaona_flow.sqlite"
        target_db = Path(getattr(db, "db_path", DB_PATH))
        with db._lock:
            src_conn = sqlite3.connect(str(target_db), timeout=15.0)
            dst_conn = sqlite3.connect(str(snap_sqlite))
            try:
                src_conn.backup(dst_conn)
            finally:
                dst_conn.close()
                src_conn.close()

        # Strip active Kaona ID session token from the exported SQLite copy so backups never leak live auth tokens!
        clean_conn = sqlite3.connect(str(snap_sqlite))
        try:
            tables = {r[0] for r in clean_conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            if "kaona_id" in tables:
                clean_conn.execute("DELETE FROM kaona_id WHERE key='token'")
                clean_conn.commit()
        finally:
            clean_conn.close()

        manifest: Dict[str, Any] = {
            "format_version": 1,
            "app": "kaona-speech",
            "version": app_version,
            "created_at": now_utc.isoformat(),
            "hostname": hostname,
            "encrypted": bool(password and password.strip()),
            "include_audio": bool(include_audio),
            "include_voice_clones": bool(include_voice_clones),
            "counts": summary["counts"],
        }

        zip_buf = io.BytesIO()
        audio_added = 0
        clones_added = 0
        with zipfile.ZipFile(zip_buf, mode="w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            zf.write(snap_sqlite, arcname="kaona_flow.sqlite")
            if include_voice_clones and VOICE_CLONES_DIR.exists():
                for f in VOICE_CLONES_DIR.rglob("*"):
                    if f.is_file():
                        rel = f.relative_to(VOICE_CLONES_DIR).as_posix()
                        zf.write(f, arcname=f"voice_clones/{rel}")
                        clones_added += 1
            if include_audio and AUDIO_DIR.exists():
                for f in AUDIO_DIR.rglob("*"):
                    if f.is_file():
                        rel = f.relative_to(AUDIO_DIR).as_posix()
                        zf.write(f, arcname=f"audio/{rel}")
                        audio_added += 1
            manifest["audio_files_included"] = audio_added
            manifest["voice_clone_files_included"] = clones_added
            zf.writestr("manifest.json", json.dumps(manifest, ensure_ascii=False, indent=2))

        raw_zip = zip_buf.getvalue()
        clean_pw = (password or "").strip()
        final_bytes = encrypt_backup_bytes(raw_zip, clean_pw) if clean_pw else raw_zip
        filename = f"Kaona-Speech-Backup-{hostname}-{date_tag}.kaona-backup"
        return final_bytes, filename, manifest
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


# Plafonds de décompression (contre une « bombe zip »). zipfile ne produit jamais
# plus d'octets que la taille déclarée d'un membre : contrôler les tailles déclarées suffit.
MAX_RESTORE_TOTAL_BYTES = 16 * 1024 ** 3
MAX_RESTORE_MEMBERS = 200_000
MAX_RESTORE_RATIO = 400


# Réglages de sécurité jamais repris d'une archive restaurée : ils gardent la valeur
# actuelle de ce poste.
PROTECTED_SETTINGS = frozenset({
    "strict_local_only",
    "mobile_gateway_enabled",
    "mobile_remote_submit_enabled",
    "suite_bridge_enabled",
    "kaona_id_sync_keys",
    "kaona_id_sync_history",
    "kaona_id_sync_conferences",
    "kaona_id_sync_voiceprints",
    "open_at_login",
})


def _check_archive_limits(zf: "zipfile.ZipFile") -> None:
    infos = zf.infolist()
    if len(infos) > MAX_RESTORE_MEMBERS:
        raise ValueError("Archive .kaona-backup refusée : trop de fichiers.")
    total = 0
    for info in infos:
        total += int(info.file_size)
        if info.file_size > 64 * 1024 ** 2 and info.file_size > MAX_RESTORE_RATIO * max(1, info.compress_size):
            raise ValueError("Archive .kaona-backup refusée : taux de compression anormal.")
    if total > MAX_RESTORE_TOTAL_BYTES:
        raise ValueError("Archive .kaona-backup refusée : contenu décompressé trop volumineux.")


def _inside(base: Path, rel: str) -> Optional[Path]:
    """Chemin de destination s'il reste dans `base`, sinon None."""
    root = base.resolve()
    dest = (root / rel).resolve()
    try:
        dest.relative_to(root)
    except ValueError:
        return None
    return dest


def inspect_vault_backup(raw_bytes: bytes, password: Optional[str] = None) -> Dict[str, Any]:
    is_encrypted = raw_bytes.startswith(BACKUP_MAGIC)
    if is_encrypted and not (password or "").strip():
        return {
            "ok": True,
            "encrypted": True,
            "locked": True,
            "size_mb": round(len(raw_bytes) / 1_048_576.0, 2),
            "manifest": None,
        }
    zip_bytes = decrypt_backup_bytes(raw_bytes, (password or "").strip() or None)
    with zipfile.ZipFile(io.BytesIO(zip_bytes), mode="r") as zf:
        names = set(zf.namelist())
        if "kaona_flow.sqlite" not in names:
            raise ValueError("Archive .kaona-backup invalide : base SQLite absente.")
        manifest = {}
        if "manifest.json" in names:
            manifest = json.loads(zf.read("manifest.json").decode("utf-8"))
        return {
            "ok": True,
            "encrypted": is_encrypted,
            "locked": False,
            "size_mb": round(len(raw_bytes) / 1_048_576.0, 2),
            "manifest": manifest,
        }


def _create_pre_restore_snapshot(db: Any) -> Optional[str]:
    try:
        AUTO_SNAPSHOT_DIR.mkdir(parents=True, exist_ok=True)
        snap_file = AUTO_SNAPSHOT_DIR / f"pre-restore-{int(time.time())}.sqlite"
        target_db = Path(getattr(db, "db_path", DB_PATH))
        with db._lock:
            src_conn = sqlite3.connect(str(target_db), timeout=15.0)
            dst_conn = sqlite3.connect(str(snap_file))
            try:
                src_conn.backup(dst_conn)
            finally:
                dst_conn.close()
                src_conn.close()
        # Keep only the 5 most recent automatic snapshots to bound disk usage
        snaps = sorted(AUTO_SNAPSHOT_DIR.glob("pre-restore-*.sqlite"), key=lambda p: p.stat().st_mtime, reverse=True)
        for old_s in snaps[5:]:
            old_s.unlink(missing_ok=True)
        return str(snap_file)
    except Exception:
        return None


def _copy_table_rows_merge(
    src_conn: sqlite3.Connection,
    dst_conn: sqlite3.Connection,
    table: str,
    natural_unique_col: Optional[str] = None,
) -> int:
    src_tables = {r[0] for r in src_conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
    if table not in src_tables:
        return 0
    src_conn.row_factory = sqlite3.Row
    dst_cols = [c[1] for c in dst_conn.execute(f"PRAGMA table_info({table})").fetchall()]
    src_cols = [c[1] for c in src_conn.execute(f"PRAGMA table_info({table})").fetchall()]
    common_cols = [c for c in dst_cols if c in src_cols]
    if not common_cols:
        return 0

    rows = src_conn.execute(f"SELECT {', '.join(common_cols)} FROM {table}").fetchall()
    merged = 0
    placeholders = ", ".join("?" for _ in common_cols)
    cols_sql = ", ".join(common_cols)

    for r in rows:
        rd = dict(r)
        if natural_unique_col and natural_unique_col in rd and rd[natural_unique_col]:
            ex = dst_conn.execute(
                f"SELECT id FROM {table} WHERE {natural_unique_col} = ? COLLATE NOCASE",
                (rd[natural_unique_col],),
            ).fetchone()
            if ex:
                upd_cols = [c for c in common_cols if c != "id"]
                set_clause = ", ".join(f"{c}=?" for c in upd_cols)
                dst_conn.execute(
                    f"UPDATE {table} SET {set_clause} WHERE id=?",
                    (*[rd[c] for c in upd_cols], ex[0]),
                )
                merged += 1
                continue
        dst_conn.execute(
            f"INSERT OR REPLACE INTO {table} ({cols_sql}) VALUES ({placeholders})",
            tuple(rd[c] for c in common_cols),
        )
        merged += 1
    return merged


def restore_vault_backup(
    db: Any,
    raw_bytes: bytes,
    mode: str = "merge",
    password: Optional[str] = None,
) -> Dict[str, Any]:
    """
    Restores a `.kaona-backup` archive in either `"merge"` (non-destructive) or `"replace"` mode.
    """
    if mode not in ("merge", "replace"):
        raise ValueError("Le mode de restauration doit être 'merge' ou 'replace'.")

    zip_bytes = decrypt_backup_bytes(raw_bytes, (password or "").strip() or None)
    tmp_dir = Path(tempfile.mkdtemp(prefix="kaona_restore_"))
    try:
        with zipfile.ZipFile(io.BytesIO(zip_bytes), mode="r") as zf:
            _check_archive_limits(zf)
            names = zf.namelist()
            if "kaona_flow.sqlite" not in names:
                raise ValueError("Archive .kaona-backup invalide : kaona_flow.sqlite manquant.")
            src_sqlite = tmp_dir / "kaona_flow.sqlite"
            src_sqlite.write_bytes(zf.read("kaona_flow.sqlite"))

            # Safe path-traversal-proof extraction of optional media folders
            restored_clones = 0
            restored_audio = 0
            for member in names:
                norm = member.replace("\\", "/").lstrip("/")
                if ".." in norm.split("/"):
                    continue
                if norm.startswith("voice_clones/") and not norm.endswith("/"):
                    rel = norm[len("voice_clones/") :]
                    if rel:
                        dest = _inside(VOICE_CLONES_DIR, rel)
                        if dest is not None:
                            if mode == "replace" or not dest.exists():
                                dest.parent.mkdir(parents=True, exist_ok=True)
                                dest.write_bytes(zf.read(member))
                                restored_clones += 1
                elif norm.startswith("audio/") and not norm.endswith("/"):
                    rel = norm[len("audio/") :]
                    if rel:
                        dest = _inside(AUDIO_DIR, rel)
                        if dest is not None:
                            if mode == "replace" or not dest.exists():
                                dest.parent.mkdir(parents=True, exist_ok=True)
                                dest.write_bytes(zf.read(member))
                                restored_audio += 1

        pre_snap = _create_pre_restore_snapshot(db)
        restored_counts: Dict[str, int] = {}

        with db._lock:
            src_conn = sqlite3.connect(str(src_sqlite))
            dst_conn = db._connect()
            try:
                if mode == "replace":
                    for tbl in (
                        "dictionary",
                        "snippets",
                        "style_profiles",
                        "notes",
                        "history",
                        "conferences",
                        "speaker_voiceprints",
                    ):
                        dst_conn.execute(f"DELETE FROM {tbl}")
                restored_counts["dictionary"] = _copy_table_rows_merge(src_conn, dst_conn, "dictionary", "word")
                restored_counts["snippets"] = _copy_table_rows_merge(src_conn, dst_conn, "snippets", "trigger_phrase")
                restored_counts["styles"] = _copy_table_rows_merge(src_conn, dst_conn, "style_profiles", None)
                restored_counts["notes"] = _copy_table_rows_merge(src_conn, dst_conn, "notes", None)
                restored_counts["history"] = _copy_table_rows_merge(src_conn, dst_conn, "history", None)
                restored_counts["conferences"] = _copy_table_rows_merge(src_conn, dst_conn, "conferences", None)
                restored_counts["voiceprints"] = _copy_table_rows_merge(src_conn, dst_conn, "speaker_voiceprints", "speaker_name")

                if mode == "replace":
                    src_tables = {r[0] for r in src_conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
                    if "settings" in src_tables:
                        for k, v in src_conn.execute("SELECT key, value FROM settings").fetchall():
                            # Une sauvegarde (reçue d'ailleurs, ou modifiée) ne doit pas
                            # pouvoir couper le mode strict, ouvrir la passerelle ou la synchro.
                            if str(k) in PROTECTED_SETTINGS or str(k).startswith("__"):
                                continue
                            dst_conn.execute(
                                "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                                (k, v),
                            )
                dst_conn.commit()
            finally:
                dst_conn.close()
                src_conn.close()

        # Re-run schema init/seed so all required defaults & indices exist
        if hasattr(db, "_init_db"):
            db._init_db()
        elif hasattr(db, "init_db"):
            db.init_db()
        return {
            "ok": True,
            "mode": mode,
            "pre_restore_snapshot": pre_snap,
            "restored_counts": restored_counts,
            "restored_voice_clones": restored_clones,
            "restored_audio_files": restored_audio,
            "summary": get_vault_summary(db),
        }
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)
