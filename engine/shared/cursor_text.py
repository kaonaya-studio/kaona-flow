"""Text formatting at the cursor and auto-learn token diffing, shared by every platform
(was in engine/win32/injector.py)."""
import difflib
import re
from typing import List, Optional, Set, Tuple

from engine.brain.lexicon import COMMON_FRENCH_STOPWORDS, FRENCH_GRAMMAR_NON_SUBAPPS, phonetic_fr_key


# Always-capitalized proper nouns when appearing after a comma or mid-sentence
ALWAYS_PROPER_NOUNS: Set[str] = {
    "kaona", "kaonaya", "uppwind", "claude", "antigravity", "tailscale",
    "pokémon", "pokemon", "pogosphere", "pokéstop", "pokédex",
    "windows", "ubuntu", "linux", "android", "ios", "iphone",
    "apple", "microsoft", "google", "gemini", "deepseek", "openai", "chatgpt",
    "ollama", "whisper", "discord", "chrome", "brave", "firefox", "edge", "davinci",
    "resolve", "lumetri", "kontakt", "valhalla", "serum", "diva", "vital",
    "worktree", "github", "gitlab", "docker", "cloudflare", "sony",
}


def format_text_for_cursor_context(
    text: str,
    before_text: Optional[str] = None,
    after_text: Optional[str] = None,
    custom_proper_nouns: Optional[Set[str]] = None,
) -> str:
    """
    Intelligently adapts leading space, trailing space, first-word capitalization,
    and boundary punctuation based on where the user placed their cursor (`before_text` & `after_text`).
    Solves:
      1. Missing space when dictating right after a period, comma, or word ('Bonjour.|Comment' -> 'Bonjour. Comment')
      2. Extra double space when the cursor already follows a space ('Bonjour. |Comment' -> 'Bonjour. Comment')
      3. Mid-sentence continuation after a comma or word ('sur Kaona Speech, |Attention' -> 'sur Kaona Speech, attention')
      4. Missing trailing space when inserting before an existing sentence ('|À mon retour' -> 'Mais c'est subjectif. À mon retour')
      5. Duplicate punctuation when inserting right before an existing period ('Voici un test|.' -> 'Voici un test')
    """
    if not text or not text.strip():
        return text

    out = text.strip()
    proper_set = ALWAYS_PROPER_NOUNS | (custom_proper_nouns or set())

    lead_space = ""
    trail_space = ""

    # --- 1. Analyze text BEFORE the cursor ---
    if before_text:
        ends_with_space = before_text[-1] in (" ", "\t", "\u00a0", "\u202f")
        trimmed_before = before_text.rstrip(" \t\u00a0\u202f")

        if trimmed_before and not trimmed_before.endswith(("\n", "\r")):
            last_char = trimmed_before[-1]

            # Opening brackets / quotes / slashes: no leading space
            if last_char in ("(", "[", "{", "/", "'", "’") or (last_char == '"' and not ends_with_space):
                lead_space = ""
            # List bullet "- " or "* " at start of line: no leading space if already spaced, keep capitalized
            elif re.search(r"(?:^|[\r\n])\s*[-*•]\s*$", before_text):
                lead_space = "" if ends_with_space else " "
            # Mid-sentence continuation: after comma, semicolon, colon, or word character
            elif last_char in (",", ";", ":") or last_char.isalnum():
                if last_char == "," and out.startswith(","):
                    out = out[1:].lstrip()
                lead_space = "" if ends_with_space else " "

                # Lowercase the first word if it is not a proper noun, acronym, or English "I"
                m_fw = re.match(r"^([A-Za-zÀ-ÿ0-9'-]+)", out)
                if m_fw:
                    fw = m_fw.group(1)
                    is_acronym = len(fw) >= 2 and fw.isupper()
                    is_english_i = fw in ("I", "I'm", "I've", "I'll", "I'd")
                    is_proper = fw.lower() in proper_set
                    if not is_acronym and not is_english_i and not is_proper and out[0].isupper():
                        out = out[0].lower() + out[1:]
            # Sentence-ending punctuation (. ! ? …): add leading space only if not already present
            # (Do NOT force out[0].upper() here because normal styles already capitalized out[0] in apply_deterministic_rules,
            # whereas if out[0] is lowercase, the user's active Style Profile explicitly requested lowercase sentence starts!)
            elif last_char in (".", "!", "?", "…"):
                if out.startswith((".","!", "?", ",")):
                    out = out.lstrip(".!?, ")
                lead_space = "" if ends_with_space else " "
            else:
                lead_space = "" if ends_with_space else " "

    # --- 2. Analyze text AFTER the cursor ---
    if after_text:
        first_after = after_text[0]
        # Cursor is placed immediately before closing/ending punctuation (e.g. "Voici ma note|.")
        if first_after in (".", ",", ";", ":", "!", "?", ")", "]", "}"):
            if out.endswith(".") and not out.endswith("..") and first_after in (".", ",", ";", ":", "!", "?"):
                out = out[:-1].rstrip()
            trail_space = ""
        # Cursor is placed immediately before a word or quote (e.g. "|À mon retour demain matin")
        elif first_after not in (" ", "\t", "\n", "\r", "\u00a0", "\u202f"):
            # If inserted in the middle of an existing sentence before a lowercase word, strip trailing period on short clauses
            if (
                first_after.islower()
                and out.endswith(".")
                and not out.endswith("..")
                and len(out.split()) <= 7
            ):
                out = out[:-1].rstrip()
            trail_space = " "

    return f"{lead_space}{out}{trail_space}"


_PUNCT_STRIP = ".,!?;:()[]{}\"'«»„“”‘’…\u00a0\u202f"


_FRENCH_INFLECTION_SUFFIXES: Set[str] = {
    "", "s", "x", "e", "es",
    "er", "é", "ée", "és", "ées", "ez",
    "ais", "ait", "aient", "ons", "ions", "iez", "ant", "ent",
    "era", "erai", "eras", "eront", "erais", "erait", "eraient",
    "ir", "is", "it", "issent", "i", "ie", "ies",
    "u", "ue", "us", "ues", "re", "t", "d", "ds", "ts",
}


_FRENCH_ALT_PAIRS: Tuple[Tuple[str, str], ...] = (
    ("al", "aux"),
    ("eau", "eaux"),
    ("if", "ive"),
    ("if", "ifs"),
    ("if", "ives"),
    ("eux", "euse"),
    ("eux", "euses"),
    ("eur", "euse"),
    ("eur", "euses"),
    ("el", "elle"),
    ("el", "els"),
    ("el", "elles"),
    ("en", "enne"),
    ("on", "onne"),
    ("et", "ette"),
    ("er", "ère"),
    ("er", "ers"),
    ("er", "ères"),
    ("eau", "el"),
    ("eau", "elle"),
    ("veau", "velle"),
)


def _strip_url_scheme_and_path(token: str) -> str:
    t = token.strip(_PUNCT_STRIP)
    t_low = t.lower()
    if t_low.startswith("https://"):
        t = t[8:]
    elif t_low.startswith("http://"):
        t = t[7:]
    if "/" in t and "." in t.split("/", 1)[0]:
        t = t.split("/", 1)[0]
    return t.strip(_PUNCT_STRIP)


def _extract_clean_tokens(s: str) -> List[str]:
    out: List[str] = []
    for raw_w in s.split():
        w = _strip_url_scheme_and_path(raw_w)
        if len(w) >= 2:
            out.append(w)
    return out


def _is_stopword_or_compound(w: str) -> bool:
    clean = w.strip(_PUNCT_STRIP)
    wl = clean.lower()
    if not wl or wl in COMMON_FRENCH_STOPWORDS or wl in FRENCH_GRAMMAR_NON_SUBAPPS:
        return True
    parts = [p for p in re.split(r"[-'’\s]+", wl) if p]
    if parts and all(
        p in COMMON_FRENCH_STOPWORDS
        or p in FRENCH_GRAMMAR_NON_SUBAPPS
        or (len(p) <= 2 and not any(c.isupper() for c in clean))
        for p in parts
    ):
        return True
    return False


def _is_proper_or_tech_term(w: str) -> bool:
    clean = w.strip(_PUNCT_STRIP)
    if not clean:
        return False
    if clean.lower() in ALWAYS_PROPER_NOUNS:
        return True
    if any(c.isupper() for c in clean):
        return True
    if any(c.isdigit() for c in clean):
        return True
    if any(c in "-_.+@/" for c in clean) and not clean.lower().startswith(("l'", "d'", "qu'", "c'", "j'", "n'", "s'", "m'", "t'")):
        return True
    return False


def _is_grammatical_inflection(ow: str, nw: str) -> bool:
    """
    Returns True if `ow` and `nw` are merely French/English grammatical inflections
    (singular/plural, masculine/feminine, verb tense/participle/infinitive such as
    `corrigé -> corriger`, `paramètre -> paramètres`, `nouveau -> nouvelle`) rather than
    a lexical/spelling correction that belongs in a global speech dictionary.
    """
    ow_l = ow.lower().strip(_PUNCT_STRIP)
    nw_l = nw.lower().strip(_PUNCT_STRIP)
    if ow_l == nw_l:
        return True

    # Do not block deliberate proper-noun / brand fixes like "Argonne" -> "Argon" or "Shoks" -> "Shokz"
    if _is_proper_or_tech_term(nw) and not (nw_l == ow_l + "s" or ow_l == nw_l + "s"):
        # Still block sentence-initial ordinary verb/noun inflections like "Corrigé" -> "Corriger"
        if any(c.isupper() for c in nw[1:]) or nw_l in ALWAYS_PROPER_NOUNS:
            return False

    # Check direct irregular/gender pairs (e.g. nouveau <-> nouvelle, actif <-> active)
    for a, b in _FRENCH_ALT_PAIRS:
        if (ow_l.endswith(a) and nw_l.endswith(b) and ow_l[:-len(a)] == nw_l[:-len(b)] and len(ow_l[:-len(a)]) >= 2) or (
            ow_l.endswith(b) and nw_l.endswith(a) and ow_l[:-len(b)] == nw_l[:-len(a)] and len(ow_l[:-len(b)]) >= 2
        ):
            return True

    # Shared stem >= 3 chars + standard French verb/noun inflection suffixes
    common_len = 0
    for ca, cb in zip(ow_l, nw_l):
        if ca == cb:
            common_len += 1
        else:
            break
    if common_len >= 3:
        suf_o = ow_l[common_len:]
        suf_n = nw_l[common_len:]
        if suf_o in _FRENCH_INFLECTION_SUFFIXES and suf_n in _FRENCH_INFLECTION_SUFFIXES:
            # Allow proper nouns with distinct pronunciation/brand spelling (e.g. "Kona" -> "Kaona" has common_len=1;
            # "Argonne" -> "Argon" has suf_o="ne", which is NOT in _FRENCH_INFLECTION_SUFFIXES!)
            if not _is_proper_or_tech_term(nw):
                return True
            # Even if sentence-initial capitalized ("Corrigé" -> "Corriger"), block standard verb/plural inflections
            if nw[0].isupper() and nw[1:].islower() and ow[0].isupper():
                return True

    return False


def _is_valid_correction_pair(ow: str, nw: str) -> bool:
    ow_c = _strip_url_scheme_and_path(ow)
    nw_c = _strip_url_scheme_and_path(nw)
    ow_l = ow_c.lower()
    nw_l = nw_c.lower()

    if not ow_c or not nw_c or ow_l == nw_l:
        return False
    if len(nw_c) < 3 or len(ow_c) < 3:
        return False
    if "\\" in nw_l:
        return False
    if _is_stopword_or_compound(ow_c) or _is_stopword_or_compound(nw_c):
        return False
    if _is_grammatical_inflection(ow_c, nw_c):
        return False
    # Two ordinary words glued together by deleting the space ("réunion demain" -> "réuniondemain") is a typo
    # fix, not a dictionary entry. Only a proper noun / brand (Kaona ya -> Kaonaya) is worth suggesting.
    if " " in ow_c and " " not in nw_c and ow_l.replace(" ", "") == nw_l and not _is_proper_or_tech_term(nw_c):
        return False

    # Normalize spoken "point" / "dot" inside ow_l when comparing against a dotted domain/URL nw_c
    ow_norm_for_sim = ow_l
    if "." in nw_c and " " in ow_l:
        ow_norm_for_sim = re.sub(r"\s+(?:point|dot)\s+", ".", ow_l)
        ow_norm_for_sim = ow_norm_for_sim.replace(" ", "")

    # Length sanity: prevent pairing a short token with a long multi-syllable unrelated token
    len_ratio = float(len(nw_c)) / float(max(1, len(ow_norm_for_sim.replace(" ", ""))))
    if len_ratio < 0.48 or len_ratio > 1.95:
        return False

    char_sim = difflib.SequenceMatcher(None, ow_norm_for_sim, nw_l).ratio()
    phon_o = phonetic_fr_key(ow_norm_for_sim)
    phon_n = phonetic_fr_key(nw_c)
    phon_sim = difflib.SequenceMatcher(None, phon_o, phon_n).ratio() if (phon_o and phon_n) else 0.0

    # First-letter & root guard: prevent pairing completely unrelated words from different parts of the sentence
    first_o = ow_norm_for_sim[0] if ow_norm_for_sim else ""
    first_n = nw_l[0] if nw_l else ""
    same_first = (first_o == first_n)
    homophone_first = (
        (first_o in "ckq" and first_n in "ckq")
        or (first_o in "scz" and first_n in "scz")
        or (first_o == "f" and nw_l.startswith("ph"))
        or (first_n == "f" and ow_norm_for_sim.startswith("ph"))
    )
    if not (same_first or homophone_first or phon_sim >= 0.90):
        return False

    if _is_proper_or_tech_term(nw_c):
        # Proper noun, brand, acronym, or dotted domain/tech identifier (e.g. Upwind -> Uppwind, docs.exemple.fr -> docs.example.fr)
        if "." in nw_c or "." in ow_c:
            return phon_sim >= 0.75 or char_sim >= 0.70
        return (phon_sim >= 0.80 and char_sim >= 0.68) or char_sim >= 0.76

    # Plain all-lowercase words: ONLY suggest if they are true ASR homophones / near-homophones
    # (e.g. "s'accade" -> "saccade", "exemplle" -> "exemple"), NEVER unrelated words!
    if len(nw_c) < 4 or len(ow_c) < 4:
        return False
    if len(nw_c) >= 7 and phon_sim >= 0.84 and char_sim >= 0.68:
        return True
    return phon_sim >= 0.88 and char_sim >= 0.75


def _match_tokens_diff(orig_tokens: List[str], after_tokens: List[str]) -> Optional[Tuple[str, str]]:
    if not orig_tokens or not after_tokens:
        return None
    orig_low = [t.lower() for t in orig_tokens]
    after_low = [t.lower() for t in after_tokens]
    matcher = difflib.SequenceMatcher(None, orig_low, after_low, autojunk=False)
    opcodes = matcher.get_opcodes()

    equal_count = sum((i2 - i1) for tag, i1, i2, j1, j2 in opcodes if tag == "equal")
    min_anchor = 0 if len(orig_tokens) == 1 else (1 if len(orig_tokens) <= 3 else max(1, int(len(orig_tokens) * 0.45)))
    if equal_count < min_anchor:
        return None

    replace_ops = [(i1, i2, j1, j2) for tag, i1, i2, j1, j2 in opcodes if tag == "replace"]
    delete_tokens = sum((i2 - i1) for tag, i1, i2, j1, j2 in opcodes if tag == "delete")
    mid_insert_tokens = sum(
        (j2 - j1)
        for idx, (tag, i1, i2, j1, j2) in enumerate(opcodes)
        if tag == "insert" and idx < len(opcodes) - 1
    )
    if not (1 <= len(replace_ops) <= 3) or delete_tokens >= 3 or mid_insert_tokens >= 2:
        return None

    candidates: List[Tuple[int, str, str]] = []
    for i1, i2, j1, j2 in replace_ops:
        span_orig = i2 - i1
        span_after = j2 - j1
        is_dotted_target = span_after == 1 and "." in after_tokens[j1]
        is_proper_two_word_target = span_after == 2 and all(t and t[0].isupper() for t in after_tokens[j1:j2])

        if (
            (span_orig in (1, 2) and span_after == 1)
            or (is_dotted_target and 1 <= span_orig <= 5)
            or (is_proper_two_word_target and span_orig in (1, 2))
        ):
            if len(orig_tokens) >= 2 and span_orig < len(orig_tokens):
                has_left_anchor = any(tag == "equal" and e_i2 == i1 for tag, _, e_i2, _, _ in opcodes)
                has_right_anchor = any(tag == "equal" and e_i1 == i2 for tag, e_i1, _, _, _ in opcodes)
                if not (has_left_anchor or has_right_anchor):
                    continue
            ow = " ".join(orig_tokens[i1:i2])
            nw = " ".join(after_tokens[j1:j2])
            if _is_valid_correction_pair(ow, nw):
                priority = 1 if _is_proper_or_tech_term(nw) else 0
                candidates.append((priority, ow, nw))

    if candidates:
        candidates.sort(key=lambda item: item[0], reverse=True)
        return (candidates[0][1], candidates[0][2])
    return None
