"""Workspace discovery and style matching shared by every platform (was in engine/win32/context.py)."""
import os
import re
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple
import psutil

from engine.brain.lexicon import COMMON_FRENCH_STOPWORDS


def discover_project_roots(extra_roots: Optional[List[str]] = None) -> List[Path]:
    """
    Auto-discovers active developer project parent folders on any user's machine
    (configured `workspace_roots`, `KAONA_WORKSPACE_ROOTS`, standard ~/Projects, ~/Code, ~/Documents/GitHub, ~/dev, plus <Drive>:\\Websites if present).
    """
    candidates: List[Path] = []
    env_roots = os.environ.get("KAONA_WORKSPACE_ROOTS", "")
    for raw in list(extra_roots or []) + [r for r in env_roots.split(os.pathsep) if r.strip()]:
        if raw and str(raw).strip():
            candidates.append(Path(str(raw).strip()).expanduser())
    home = Path.home()
    if os.name == "nt":
        for drv in "CDEFG":
            candidates.append(Path(f"{drv}:\\Websites"))
    candidates.extend(
        [
            home / "Websites",
            home / "Projects",
            home / "Code",
            home / "dev",
            home / "Developer",
            home / "Repos",
            home / "GitHub",
            home / "workspace",
            home / "src",
            home / "Documents" / "GitHub",
            home / "Documents" / "Projects",
            home / "source" / "repos",
        ]
    )
    out: List[Path] = []
    seen: Set[str] = set()
    for p in candidates:
        try:
            if p.exists() and p.is_dir():
                key = str(p.resolve()).lower()
                if key not in seen:
                    seen.add(key)
                    out.append(p)
        except Exception:
            pass
    return out


SKIP_SCAN_DIRS: Set[str] = {
    "node_modules", ".venv", "venv", ".git", "dist", "build", ".next",
    "__pycache__", "target", ".turbo", ".cache", "coverage", "release",
}


CODE_EXTENSIONS: Set[str] = {
    ".tsx", ".ts", ".py", ".mjs", ".cjs", ".js", ".jsx", ".css",
    ".json", ".md", ".swift", ".kt", ".sql", ".sh", ".ps1",
}


_WORKSPACE_CACHE: Dict[str, Tuple[float, Dict[str, str], List[str]]] = {}


def get_workspace_file_index(
    win_info: Optional[Dict[str, Any]] = None,
    extra_roots: Optional[List[str]] = None,
) -> Tuple[Dict[str, str], List[str]]:
    """
    Returns (stem_or_filename_map, hotword_stems) for the active workspace across discovered project roots.
    Cached for 60 seconds so lookup takes < 0.1 ms.
    """
    roots = discover_project_roots(extra_roots)
    win_info = win_info or {}
    title_low = (win_info.get("window_title") or "").lower()
    app_low = f"{win_info.get('app_name', '')} {win_info.get('app_exe', '')}".lower()

    matched_dir: Optional[Path] = None
    for root_p in roots:
        try:
            for d in root_p.iterdir():
                if d.is_dir() and not d.name.startswith((".", "_")):
                    if len(d.name) >= 3 and d.name.lower() in title_low:
                        matched_dir = d
                        break
            if matched_dir is not None:
                break
        except Exception:
            pass

    # Fallback: check active IDE process cwd if available
    if matched_dir is None and win_info.get("pid"):
        try:
            cwd = Path(psutil.Process(int(win_info["pid"])).cwd())
            if cwd.exists() and (cwd / ".git").exists():
                matched_dir = cwd
        except Exception:
            pass

    cache_key = str(matched_dir).lower() if matched_dir else (
        "__dev_default__" if any(k in app_low for k in ("antigravity", "code", "cursor", "claude", "terminal", "powershell")) else "__none__"
    )
    if cache_key == "__none__":
        return {}, []

    now = time.time()
    cached = _WORKSPACE_CACHE.get(cache_key)
    if cached and (now - cached[0]) < 60.0:
        return cached[1], cached[2]

    dirs_to_scan: List[Path] = []
    if matched_dir is not None:
        dirs_to_scan.append(matched_dir)
    else:
        # Pick up to 3 most recently modified git repos in the user's discovered roots
        recent_repos: List[Tuple[float, Path]] = []
        for root_p in roots[:3]:
            try:
                for d in root_p.iterdir():
                    if d.is_dir() and not d.name.startswith((".", "_")):
                        recent_repos.append((d.stat().st_mtime, d))
            except Exception:
                pass
        recent_repos.sort(key=lambda pair: pair[0], reverse=True)
        dirs_to_scan.extend(d for _, d in recent_repos[:3])

    file_map: Dict[str, str] = {}
    hotword_stems: List[str] = []
    seen_stems: Set[str] = set()

    for base_dir in dirs_to_scan:
        try:
            for root_str, dirnames, filenames in os.walk(str(base_dir)):
                dirnames[:] = [d for d in dirnames if d not in SKIP_SCAN_DIRS and not d.startswith(".")]
                for fname in filenames:
                    ext = os.path.splitext(fname)[1].lower()
                    if ext not in CODE_EXTENSIONS:
                        continue
                    stem = os.path.splitext(fname)[0]
                    if len(stem) < 3:
                        continue
                    norm_stem = re.sub(r"[^a-z0-9]", "", stem.lower())
                    if not norm_stem:
                        continue
                    # Map both (norm_stem + ext) -> exact filename, and norm_stem -> exact filename
                    file_map[f"{norm_stem}{ext}"] = fname
                    if norm_stem not in file_map:
                        file_map[norm_stem] = fname
                    if (
                        (any(c.isupper() for c in stem[1:]) or "_" in stem or "-" in stem)
                        and stem.lower() not in COMMON_FRENCH_STOPWORDS
                        and stem.lower() not in seen_stems
                        and len(hotword_stems) < 35
                    ):
                        seen_stems.add(stem.lower())
                        hotword_stems.append(stem)
            # Also scan package.json / CLAUDE.md / README.md in the workspace root for project domain terms
            for doc_name in ("CLAUDE.md", "README.md", "package.json"):
                doc_path = base_dir / doc_name
                if doc_path.exists():
                    try:
                        snippet_txt = doc_path.read_text(encoding="utf-8", errors="ignore")[:4000]
                        for m in re.finditer(r"\b([A-Z][a-zA-Z0-9_-]{2,22}|[a-z]+[A-Z][a-zA-Z0-9]{1,20})\b", snippet_txt):
                            tok = m.group(1)
                            tok_low = tok.lower()
                            if (
                                tok_low not in COMMON_FRENCH_STOPWORDS
                                and tok_low not in seen_stems
                                and len(hotword_stems) < 45
                            ):
                                seen_stems.add(tok_low)
                                hotword_stems.append(tok)
                    except Exception:
                        pass
        except Exception:
            pass

    _WORKSPACE_CACHE[cache_key] = (now, file_map, hotword_stems)
    return file_map, hotword_stems


def match_style_profile(
    win_info: Dict[str, Any], style_profiles: List[Dict[str, Any]]
) -> Dict[str, Any]:
    """
    Matches the active window against configured style profiles (`code`, `chat`, `email`, `creative`, `default`).
    """
    haystack = f"{win_info.get('app_exe', '')} {win_info.get('app_name', '')} {win_info.get('window_title', '')}".lower()
    default_prof = None
    for prof in style_profiles:
        if prof.get("id") == "default":
            default_prof = prof
            continue
        patterns = prof.get("app_patterns") or []
        for pat in patterns:
            if pat and pat.lower() in haystack:
                return prof
    return default_prof or (style_profiles[0] if style_profiles else {"id": "default", "name": "Universel", "tone_prompt": ""})
