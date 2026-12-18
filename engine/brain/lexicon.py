import difflib
import json
import re
import unicodedata
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

POKEMON_JSON_PATH = Path(__file__).resolve().parent / "pokemon_lexicon.json"

# Known Kaona & Uppwind sub-applications for exact compound snapping
KAONA_SUBAPPS = [
    # Fiche 02 : chaque app de la suite doit figurer ici. Un nom absent est « rapproché » du plus
    # proche : « Files » devenait « Lens » (0,67), « Wheel » devenait « Reel ».
    "Files",
    "Frame",
    "Studio",
    "Capture",
    "Wheel",
    "Clipboard",
    "Create",
    "PDF",
    "Speech",
    "Flow",
    "Sample",
    "Lens",
    "Darkroom",
    "Player",
    "Player Desktop",
    "Video",
    "Video Player",
    "Music",
    "Music Player",
    "Cinema",
    "Cinéma",
    "OS",
    "Trail",
    "Sun",
    "Reel",
    "Keys",
    "Apps",
    "ID",
    "Handoff",
]

UPPWIND_SUBAPPS = [
    "Studio",
    "Studio Advanced",
    "Studio Atelier",
    "OS",
    "Link",
    "Records",
    "Rec",
    "Packs",
]

# Common French/English tech, music production, gaming & internet slang (generic examples;
# personal words belong in the user's own dictionary, stored on each computer)
SLANG_AND_TECH_LEXICON: Dict[str, str] = {
    # Git / Dev workflow
    "worktree": "Worktree",
    "worktrees": "Worktrees",
    "worksheet": "Worksheet",  # overridden to Worktree in a Git context
    "github": "GitHub",
    "git hub": "GitHub",
    "vs code": "VS Code",
    "javascript": "JavaScript",
    "typescript": "TypeScript",
    "récapulatif": "récapitulatif",
    # Music production tools
    "valhalla": "Valhalla",
    "valhalla vintage verb": "Valhalla Vintage Verb",
    "fabfilter": "FabFilter",
    "fabfilter pro-q": "FabFilter Pro-Q",
    "diva": "Diva",
    "serum": "Serum",
    "kontakt": "Kontakt",
    "omnisphere": "Omnisphere",
    "keyscape": "Keyscape",
    "spitfire": "Spitfire",
    "albion one": "Albion One",
    "albion neo": "Albion Neo",
    # Gaming slang
    "gameplay": "gameplay",
    "speedrun": "speedrun",
    "lag": "lag",
    "noob": "noob",
    # Franglais & Internet Slang
    "banger": "banger",
    "lowkey": "lowkey",
    "low key": "lowkey",
    "cringe": "cringe",
    "legit": "legit",
    "vibe coding": "vibe coding",
    "workflow": "workflow",
    "settings": "settings",
    "feedback": "feedback",
    "feedbacks": "feedbacks",
    "toggle": "Toggle",
    "push-to-talk": "Push-to-Talk",
    "hands-free": "Hands-Free",
    "brainstormer": "brainstormer",
    "brainstorming": "brainstorming",
    "uploader": "uploader",
    "downloader": "downloader",
    "streamer": "streamer",
    "overkill": "overkill",
    "borderline": "borderline",
    "too much": "too much",
    "next level": "next level",
    "red flag": "red flag",
    "green flag": "green flag",
    "hotfix": "hotfix",
    "pull request": "pull request",
    "frontend": "frontend",
    "backend": "backend",
    "fullstack": "fullstack",
    "azerty": "AZERTY",
    "qwerty": "QWERTY",
    "audio spectrum": "Audio Spectrum",
    "class morphism": "glassmorphism",
    "glass morphism": "glassmorphism",
    "glassmorphisme": "glassmorphism",
    "class morphisme": "glassmorphism",
    "task bar": "Taskbar",
}

# French grammar words & pronouns that must NEVER be fuzzy-matched as a Kaona/Uppwind sub-app name (e.g. "Kaona qui" != "Kaona Keys")
FRENCH_GRAMMAR_NON_SUBAPPS: Set[str] = {
    "qui", "que", "qu", "quoi", "dont", "où", "ou", "et", "mais", "car", "donc", "or", "ni",
    "pour", "avec", "sans", "dans", "sur", "sous", "vers", "chez", "par", "en", "entre", "contre",
    "est", "sont", "était", "étaient", "sera", "seront", "serait", "soit", "soient", "été", "être",
    "a", "ai", "as", "avons", "avez", "ont", "avait", "avaient", "aura", "aurait", "avoir",
    "peut", "peux", "peuvent", "pouvait", "pourrait", "puisse", "pouvoir",
    "veut", "veux", "voulait", "voudrais", "voudrait", "vouloir",
    "doit", "dois", "devrait", "faut", "fallait", "faudrait", "va", "vais", "vont", "aller",
    "fait", "faire", "fais", "font", "dit", "dire", "voit", "voir", "sait", "savoir",
    "ne", "pas", "plus", "jamais", "rien", "personne", "aucun", "aucune", "très", "trop", "bien", "mal", "peu",
    "tout", "tous", "toute", "toutes", "ce", "cet", "cette", "ces", "ça", "cela", "ceci",
    "un", "une", "le", "la", "les", "du", "de", "des", "au", "aux", "mon", "ton", "son", "ma", "ta", "sa",
    "mes", "tes", "ses", "notre", "votre", "leur", "leurs", "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles",
    "se", "me", "te", "lui", "y", "même", "mêmes", "autre", "autres", "aussi", "ainsi", "alors", "après", "avant",
    "comme", "comment", "quand", "si", "ici", "là", "oui", "non", "merci", "bonjour", "salut", "bravo",
}

# Spoken Emoji Dictation Map (English & French names -> Unicode Emoji)
SPOKEN_EMOJI_MAP: Dict[str, str] = {
    # Faces & Smiles
    "sweat smile": "😅",
    "grinning sweat": "😅",
    "awkward smile": "😅",
    "nervous smile": "😅",
    "cold sweat smile": "😅",
    "sourire gêné": "😅",
    "goutte de sueur": "😅",
    "sourire goutte de sueur": "😅",
    "smiley": "😊",
    "smiley face": "😊",
    "smile": "😊",
    "happy": "😊",
    "happy face": "😊",
    "blush": "😊",
    "sourire": "😊",
    "visage souriant": "😊",
    "qui sourit": "😊",
    "grin": "😄",
    "grinning": "😄",
    "big smile": "😄",
    "grand sourire": "😄",
    "beaming": "😁",
    "sunglasses": "😎",
    "cool": "😎",
    "smiling with sunglasses": "😎",
    "lunettes de soleil": "😎",
    "avec lunettes de soleil": "😎",
    "laughing": "😂",
    "joy": "😂",
    "tears of joy": "😂",
    "crying laughing": "😂",
    "laughing crying": "😂",
    "lol": "😂",
    "mort de rire": "😂",
    "pleure de rire": "😂",
    "qui pleure de rire": "😂",
    "mdr": "😂",
    "rofl": "🤣",
    "rolling on the floor laughing": "🤣",
    "plié de rire": "🤣",
    "wink": "😉",
    "winking": "😉",
    "winking face": "😉",
    "clin d'œil": "😉",
    "clin d'oeil": "😉",
    "heart eyes": "😍",
    "love eyes": "😍",
    "yeux en cœur": "😍",
    "yeux en coeur": "😍",
    "smiling with hearts": "🥰",
    "hearts face": "🥰",
    "in love": "🥰",
    "amoureux": "🥰",
    "entouré de cœurs": "🥰",
    "kiss": "😘",
    "blowing kiss": "😘",
    "kissing heart": "😘",
    "bisou": "😘",
    "star struck": "🤩",
    "star eyes": "🤩",
    "yeux étoiles": "🤩",
    "étoiles dans les yeux": "🤩",
    "party face": "🥳",
    "partying": "🥳",
    "partying face": "🥳",
    "visage fête": "🥳",
    "thinking": "🤔",
    "thinking face": "🤔",
    "hmm": "🤔",
    "qui réfléchit": "🤔",
    "réfléchit": "🤔",
    "pensif": "🤔",
    "salute": "🫡",
    "saluting": "🫡",
    "saluting face": "🫡",
    "salut militaire": "🫡",
    "melting": "🫠",
    "melting face": "🫠",
    "qui fond": "🫠",
    "upside down": "🙃",
    "upside down face": "🙃",
    "tête à l'envers": "🙃",
    "rolling eyes": "🙄",
    "eye roll": "🙄",
    "yeux au ciel": "🙄",
    "grimacing": "😬",
    "grimace": "😬",
    "shushing": "🤫",
    "shh": "🤫",
    "chut": "🤫",
    "hand over mouth": "🤭",
    "oops": "🤭",
    "oups": "🤭",
    "peeking": "🫣",
    "monocle": "🧐",
    "nerd": "🤓",
    "geek": "🤓",
    "angel": "😇",
    "innocent": "😇",
    "halo": "😇",
    "ange": "😇",
    "smirk": "😏",
    "smirking": "😏",
    "sourire en coin": "😏",
    "unamused": "😒",
    "blasé": "😒",
    "relieved": "😌",
    "soulagé": "😌",
    "sad": "😔",
    "pensive": "😔",
    "triste": "😔",
    "sleeping": "😴",
    "sleepy": "😴",
    "zzz": "😴",
    "endormi": "😴",
    "qui dort": "😴",
    "yawning": "🥱",
    "yawn": "🥱",
    "bâillement": "🥱",
    "drooling": "🤤",
    "drool": "🤤",
    "yum": "😋",
    "delicious": "😋",
    "miam": "😋",
    "tongue": "😜",
    "wink tongue": "😜",
    "tire la langue": "😜",
    "zany": "🤪",
    "crazy": "🤪",
    "crazy face": "🤪",
    "money mouth": "🤑",
    "hug": "🤗",
    "hugging": "🤗",
    "câlin": "🤗",
    "speechless": "😶",
    "no mouth": "😶",
    "neutral": "😐",
    "poker face": "😐",
    "raised eyebrow": "🤨",
    "skeptical": "🤨",
    "suspicious": "🤨",
    "sourcil levé": "🤨",
    "exploding head": "🤯",
    "mind blown": "🤯",
    "cerveau qui explose": "🤯",
    "flushed": "😳",
    "embarrassed": "😳",
    "pleading": "🥺",
    "pleading face": "🥺",
    "puppy eyes": "🥺",
    "yeux doux": "🥺",
    "holding back tears": "🥹",
    "touched": "🥹",
    "ému": "🥹",
    "crying": "😢",
    "cry": "😢",
    "tear": "😢",
    "sad tear": "😢",
    "larme": "😢",
    "sob": "😭",
    "sobbing": "😭",
    "loudly crying": "😭",
    "qui pleure": "😭",
    "en larmes": "😭",
    "scream": "😱",
    "screaming": "😱",
    "shocked": "😱",
    "weary": "😩",
    "exhausted": "😩",
    "épuisé": "😩",
    "angry": "😠",
    "mad": "😠",
    "en colère": "😠",
    "fâché": "😠",
    "rage": "😡",
    "furious": "😡",
    "furieux": "😡",
    "cursing": "🤬",
    "swearing": "🤬",
    "skull": "💀",
    "dead": "💀",
    "tête de mort": "💀",
    "crâne": "💀",
    "poop": "💩",
    "caca": "💩",
    "clown": "🤡",
    "ghost": "👻",
    "fantôme": "👻",
    "alien": "👽",
    "robot": "🤖",
    "devil": "😈",
    "diable": "😈",
    # Hands & Gestures
    "thumbs up": "👍",
    "thumb up": "👍",
    "like": "👍",
    "pouce en l'air": "👍",
    "pouce haut": "👍",
    "pouce": "👍",
    "thumbs down": "👎",
    "thumb down": "👎",
    "pouce en bas": "👎",
    "ok hand": "👌",
    "okay hand": "👌",
    "ok": "👌",
    "chef kiss": "🤌",
    "pinched fingers": "🤌",
    "peace": "✌️",
    "victory": "✌️",
    "victoire": "✌️",
    "crossed fingers": "🤞",
    "fingers crossed": "🤞",
    "doigts croisés": "🤞",
    "rock on": "🤘",
    "call me": "🤙",
    "shaka": "🤙",
    "wave": "👋",
    "waving": "👋",
    "waving hand": "👋",
    "coucou": "👋",
    "clap": "👏",
    "clapping": "👏",
    "applause": "👏",
    "bravo": "👏",
    "applaudissements": "👏",
    "raised hands": "🙌",
    "celebrate": "🙌",
    "mains en l'air": "🙌",
    "heart hands": "🫶",
    "mains en cœur": "🫶",
    "mains en coeur": "🫶",
    "handshake": "🤝",
    "poignée de main": "🤝",
    "pray": "🙏",
    "praying": "🙏",
    "folded hands": "🙏",
    "thank you": "🙏",
    "please": "🙏",
    "prière": "🙏",
    "merci": "🙏",
    "muscle": "💪",
    "flex": "💪",
    "biceps": "💪",
    "strong": "💪",
    "force": "💪",
    "point up": "☝️",
    "point down": "👇",
    "point left": "👈",
    "point right": "👉",
    "fist": "👊",
    "fist bump": "👊",
    "poing": "👊",
    "facepalm": "🤦",
    "shrug": "🤷",
    "shrugging": "🤷",
    "dancing man": "🕺",
    "man dancing": "🕺",
    "danseur": "🕺",
    "dancing": "💃",
    "dancing woman": "💃",
    "dancer": "💃",
    "danseuse": "💃",
    "eyes": "👀",
    "looking eyes": "👀",
    "side eye": "👀",
    "yeux": "👀",
    "brain": "🧠",
    "cerveau": "🧠",
    # Hearts, Symbols & Objects
    "heart": "❤️",
    "red heart": "❤️",
    "love": "❤️",
    "cœur": "❤️",
    "coeur": "❤️",
    "cœur rouge": "❤️",
    "coeur rouge": "❤️",
    "broken heart": "💔",
    "cœur brisé": "💔",
    "coeur brisé": "💔",
    "fire heart": "❤️‍🔥",
    "heart on fire": "❤️‍🔥",
    "sparkling heart": "💖",
    "blue heart": "💙",
    "cœur bleu": "💙",
    "coeur bleu": "💙",
    "green heart": "💚",
    "cœur vert": "💚",
    "coeur vert": "💚",
    "yellow heart": "💛",
    "cœur jaune": "💛",
    "coeur jaune": "💛",
    "purple heart": "💜",
    "cœur violet": "💜",
    "coeur violet": "💜",
    "black heart": "🖤",
    "cœur noir": "🖤",
    "coeur noir": "🖤",
    "white heart": "🤍",
    "cœur blanc": "🤍",
    "coeur blanc": "🤍",
    "orange heart": "🧡",
    "cœur orange": "🧡",
    "coeur orange": "🧡",
    "fire": "🔥",
    "lit": "🔥",
    "flame": "🔥",
    "feu": "🔥",
    "flamme": "🔥",
    "sparkles": "✨",
    "sparkle": "✨",
    "magic": "✨",
    "étincelles": "✨",
    "étoiles": "✨",
    "star": "⭐",
    "gold star": "⭐",
    "étoile": "⭐",
    "glowing star": "🌟",
    "shooting star": "💫",
    "lightning": "⚡",
    "zap": "⚡",
    "bolt": "⚡",
    "éclair": "⚡",
    "boom": "💥",
    "explosion": "💥",
    "100": "💯",
    "hundred": "💯",
    "hundred points": "💯",
    "rocket": "🚀",
    "launch": "🚀",
    "fusée": "🚀",
    "party": "🎉",
    "party popper": "🎉",
    "tada": "🎉",
    "celebration": "🎉",
    "confetti": "🎉",
    "confettis": "🎉",
    "fête": "🎉",
    "balloon": "🎈",
    "trophy": "🏆",
    "trophée": "🏆",
    "crown": "👑",
    "king": "👑",
    "couronne": "👑",
    "medal": "🥇",
    "gold medal": "🥇",
    "médaille": "🥇",
    "gem": "💎",
    "diamond": "💎",
    "diamant": "💎",
    "money bag": "💰",
    "money": "💰",
    "money wings": "💸",
    "chart up": "📈",
    "stonks": "📈",
    "chart down": "📉",
    "check": "✅",
    "check mark": "✅",
    "green check": "✅",
    "validé": "✅",
    "cross": "❌",
    "cross mark": "❌",
    "red cross": "❌",
    "croix rouge": "❌",
    "warning": "⚠️",
    "alert": "⚠️",
    "attention": "⚠️",
    "question": "❓",
    "exclamation": "❗",
    "bulb": "💡",
    "light bulb": "💡",
    "idea": "💡",
    "ampoule": "💡",
    "idée": "💡",
    "pin": "📌",
    "pushpin": "📌",
    "épingle": "📌",
    "link": "🔗",
    "lien": "🔗",
    "lock": "🔒",
    "cadenas": "🔒",
    "key": "🔑",
    "clé": "🔑",
    "gear": "⚙️",
    "wrench": "🔧",
    "hourglass": "⏳",
    "sablier": "⏳",
    "alarm": "⏰",
    "réveil": "⏰",
    "stopwatch": "⏱️",
    "calendar": "📅",
    "calendrier": "📅",
    "music": "🎵",
    "musical note": "🎵",
    "musique": "🎵",
    "note de musique": "🎵",
    "musical notes": "🎶",
    "notes de musique": "🎶",
    "headphones": "🎧",
    "casque": "🎧",
    "microphone": "🎤",
    "micro": "🎤",
    "guitar": "🎸",
    "guitare": "🎸",
    "piano": "🎹",
    "drums": "🥁",
    "movie": "🎬",
    "cinema": "🎬",
    "film": "🎬",
    "popcorn": "🍿",
    "camera": "📷",
    "photo": "📷",
    "laptop": "💻",
    "computer": "💻",
    "phone": "📱",
    "iphone": "📱",
    "coffee": "☕",
    "café": "☕",
    "beer": "🍺",
    "bière": "🍺",
    "cheers": "🍻",
    "santé": "🍻",
    "champagne": "🥂",
    "wine": "🍷",
    "vin": "🍷",
    "pizza": "🍕",
    "burger": "🍔",
    "cake": "🎂",
    "gâteau": "🎂",
    "sun": "☀️",
    "soleil": "☀️",
    "moon": "🌙",
    "lune": "🌙",
    "rainbow": "🌈",
    "arc-en-ciel": "🌈",
    "cloud": "☁️",
    "nuage": "☁️",
    "snowflake": "❄️",
    "neige": "❄️",
    "wave water": "🌊",
    "vague": "🌊",
    "earth": "🌍",
    "world": "🌍",
    "french flag": "🇫🇷",
    "flag france": "🇫🇷",
    "drapeau français": "🇫🇷",
    "us flag": "🇺🇸",
    "uk flag": "🇬🇧",
}

_SORTED_EMOJI_KEYS = sorted(SPOKEN_EMOJI_MAP.keys(), key=len, reverse=True)
_EMOJI_NAMES_ALTERNATION = "|".join(re.escape(k) for k in _SORTED_EMOJI_KEYS)
# Matches "<name> emoji" or "emoji <name>" (with optional trailing period/comma cleanup)
SPOKEN_EMOJI_SUFFIX_RE = re.compile(
    rf"\b({_EMOJI_NAMES_ALTERNATION})\s+(?:emojis?|émojis?|émoticônes?)\b\.?",
    flags=re.IGNORECASE,
)
SPOKEN_EMOJI_PREFIX_RE = re.compile(
    rf"\b(?:emojis?|émojis?|émoticônes?)\s+({_EMOJI_NAMES_ALTERNATION})\b\.?",
    flags=re.IGNORECASE,
)


def replace_spoken_emojis(text: str) -> Tuple[str, List[str]]:
    """
    Replaces spoken emoji names ('sweat smile emoji', 'smiley emoji', 'sunglasses emoji',
    'fire emoji', 'émoji clin d'œil', 'émoji feu', etc.) with their actual Unicode emoji character,
    matching the Emoji Dictation feature.
    Never alters standalone general words like "un emoji" or "l'émoji".
    """
    if not text or ("emoji" not in text.lower() and "émoji" not in text.lower() and "émoticône" not in text.lower()):
        return text, []

    matched: List[str] = []

    def _sub_suffix(m: re.Match) -> str:
        name = re.sub(r"\s+", " ", m.group(1).strip().lower())
        em = SPOKEN_EMOJI_MAP.get(name)
        if em:
            matched.append(em)
            return em
        return m.group(0)

    def _sub_prefix(m: re.Match) -> str:
        name = re.sub(r"\s+", " ", m.group(1).strip().lower())
        em = SPOKEN_EMOJI_MAP.get(name)
        if em:
            matched.append(em)
            return em
        return m.group(0)

    out = SPOKEN_EMOJI_SUFFIX_RE.sub(_sub_suffix, text)
    out = SPOKEN_EMOJI_PREFIX_RE.sub(_sub_prefix, out)
    return out, matched

# Common French words that must NEVER be fuzzy-replaced by a Pokémon or proper noun
COMMON_FRENCH_STOPWORDS: Set[str] = {
    "alors", "après", "assez", "attention", "aucun", "aucune", "audio", "aussi", "autre", "autres",
    "auto", "avant", "avec", "avoir", "beaucoup", "bien", "bon", "bonne", "boulot", "bouton",
    "macro", "micro", "radio", "spectrum", "spectre", "video", "pastille", "pilule", "latence", "lag", "laguer",
    "boutons", "branche", "c'est", "cela", "celui", "certain", "certaine", "certaines",
    "certains", "cette", "chacun", "changer", "chantier", "chaque", "chercher", "chose",
    "choses", "clavier", "client", "code", "coder", "comme", "comment", "communiquer",
    "compte", "context", "contexte", "contextes", "continuer", "contre", "copie", "corbeille", "corriger", "création", "créer",
    "curseur", "dans", "Depuis", "dernier", "dernière", "design", "desktop", "dessus",
    "dictation", "dictations", "dictée", "dictées", "dictionnaire", "dictionnaires",
    "prompt", "prompts", "prompte", "promptes", "statut", "statuts", "module", "modules",
    "script", "scripts", "serveur", "serveurs", "route", "routes", "index", "composant", "composants",
    "deux", "deviner", "différent", "différente", "différentes", "différents", "dire",
    "directement", "disques", "donc", "donner", "dormir", "dossier", "dossiers", "droit",
    "droite", "écran", "écrire", "éditer", "effet", "effets", "également", "elle", "elles",
    "encore", "endroit", "anglais", "enlever", "ensemble", "ensuite", "entre", "envie",
    "envoyer", "erreur", "espace", "essayer", "était", "étant", "état", "être", "exemple",
    "exemples", "explications", "exporter", "façon", "faire", "fait", "faite", "falloir",
    "faut", "fenêtre", "fenêtres", "fichier", "fichiers", "fin", "fois", "fonction",
    "fonctionne", "fonctionnel", "fonctionnelle", "fonctionnalités", "format", "français",
    "galerie", "garder", "gauche", "géré", "gérer", "global", "globale", "globalement",
    "grand", "grande", "gros", "guider", "heure", "heures", "histoire", "icône", "idée",
    "idées", "image", "images", "implémenter", "important", "importante", "importantes",
    "importer", "informations", "instrument", "intégrer", "intelligent", "intelligente",
    "interface", "internet", "jamais", "jour", "jours", "juste", "laquelle", "laisser",
    "lance", "lances", "lancent", "lancé", "lancée", "lancés", "lancées", "lancement",
    "charge", "charges", "chargent", "chargé", "chargée", "chargement",
    "monte", "montes", "montent", "monté", "montée", "passe", "passes", "passent", "passé", "passée",
    "ferme", "fermes", "ferment", "fermé", "fermée", "ouvre", "ouvres", "ouvrent", "ouvert", "ouverte",
    "tourne", "tournes", "tournent", "tourné", "démarre", "démarres", "démarrent", "démarré", "démarrage",
    "arrête", "arrêtes", "arrêtent", "arrêté", "affiche", "affiches", "affichent", "affiché", "affichage",
    "lancer", "langue", "langues", "lequel", "lesquelles", "leur", "leurs", "lien",
    "ligne", "lire", "liste", "local", "logiciel", "logiciels", "long", "longue",
    "lorsque", "machine", "maintenant", "mais", "manière", "manque", "maquette",
    "maquettes", "marcher", "matin", "meilleur", "meilleure", "meilleures", "mélanger",
    "même", "message", "mettre", "mieux", "mobile", "mode", "modèle", "modèles", "moins",
    "moment", "monde", "montrer", "morceau", "morceaux", "mot", "mots", "moteur", "moyen",
    "musique", "niveau", "nom", "noms", "normal", "note", "notes", "notre", "nouveau",
    "nouvelle", "nouvelles", "nuit", "objet", "occasion", "onglet", "onglets", "ordinateur",
    "originel", "ouvert", "ouverte", "ouvrir", "page", "pages", "parce", "parfois",
    "parler", "parmi", "part", "particulier", "particulière", "particulièrement", "partie",
    "partir", "passer", "pendant", "penser", "permet", "permettre", "pertinence",
    "pertinent", "pertinente", "petit", "petite", "petits", "peut", "peut-être", "peux",
    "photo", "photos", "phrase", "phrases", "place", "planifier", "plateforme",
    "plateformes", "plein", "plutôt", "point", "points", "ponctuation", "possible",
    "pour", "pourquoi", "pourrait", "pouvoir", "premier", "première", "prendre", "près",
    "présenter", "presque", "privé", "privée", "privées", "problème", "problèmes",
    "procéder", "prochain", "prochaine", "projet", "projets", "propos", "propose",
    "proposer", "propre", "propres", "puis", "puisque", "puisse", "qualité", "quand",
    "quel", "quelle", "quelles", "quelque", "quelques", "quels", "question", "questions",
    "quoi", "raccourci", "raccourcis", "rapport", "recherche", "rechercher", "rectifié",
    "redémarrer", "réfléchir", "reformulation", "regarder", "remettre", "rendre",
    "rendu", "réponse", "reprendre", "réseau", "résolu", "ressemble", "ressources",
    "reste", "rester", "retour", "retourner", "réveiller", "revenir", "rien", "sans",
    "savoir", "chercher", "écran", "selon", "semble", "service", "seul", "seule",
    "seulement", "simple", "simplement", "site", "soir", "soit", "sont", "sorte",
    "souris", "sous", "souvent", "spécifique", "sport", "stockage", "studio", "style",
    "suivant", "suite", "sujet", "super", "synchronisation", "synchronisé", "synchronisée",
    "synchroniser", "système", "tableau", "tâche", "tâches", "tant", "tard", "téléchargé",
    "télécharger", "téléphone", "temps", "terme", "termes", "terminé", "terminer",
    "test", "tester", "texte", "touche", "touches", "toujours", "tous", "tout", "toute",
    "toutes", "train", "transcrire", "travailler", "très", "trois", "trop", "trouve",
    "trouver", "utiliser", "valider", "vélo", "venir", "vers", "version", "veut", "veux",
    "vidéo", "vide", "vient", "ville", "visuel", "visuelle", "visuellement", "vitrine",
    "voilà", "voir", "vois", "voix", "voulais", "vouloir", "vraiment", "vue",
}


def strip_accents(s: str) -> str:
    return "".join(
        c for c in unicodedata.normalize("NFD", s) if unicodedata.category(c) != "Mn"
    )


def phonetic_fr_key(text: str) -> str:
    """
    Computes a compact French/Bilingual phonetic skeleton so homophones and ASR
    approximations ('Dracaufeu' vs 'drap au feu', 'Kaona' vs 'Kona', 'Pikachu' vs 'Pikatchu') map to identical or near-identical keys.
    """
    if not text:
        return ""
    s = text.lower().strip()
    # Replace French vowel/consonant digraphs before stripping accents
    s = re.sub(r"[éèêë]", "e", s)
    s = re.sub(r"[àâä]", "a", s)
    s = re.sub(r"[îï]", "i", s)
    s = re.sub(r"[ôö]", "o", s)
    s = re.sub(r"[ùûü]", "u", s)
    s = s.replace("ç", "s").replace("œ", "e")
    s = strip_accents(s)
    # Remove spaces, hyphens, apostrophes, punctuation
    s = re.sub(r"[^a-z0-9]", "", s)
    if not s:
        return ""

    # Digraphs & trigraphs
    s = s.replace("eau", "o").replace("au", "o")
    s = s.replace("ou", "u").replace("eu", "e")
    s = s.replace("ph", "f")
    s = s.replace("qu", "k").replace("ck", "k").replace("q", "k")
    s = re.sub(r"c(?=[aoulr])", "k", s)
    s = re.sub(r"c(?=[eiy])", "s", s)
    s = s.replace("sch", "sh").replace("ch", "sh")
    # Strip silent French 'h' (outside 'sh') so 'Mathis' == 'MATIS' == 'Matis' -> 'matis'
    s = re.sub(r"(?<!s)h", "", s)
    # Preserve intervocalic /j/ in 'aya' / 'aia' ('Kaonaya' == 'Kaonaia' == 'Kaona Ya' -> 'kaonaia')
    s = re.sub(r"a[iy](?=[aeiou])", "ay", s)
    s = s.replace("ai", "e").replace("ei", "e")
    s = s.replace("y", "i")
    s = re.sub(r"(?:ain|ein|aim|eim|in|im)(?=[bcdfghjklmpqrstvwxz]|$)", "in", s)
    s = re.sub(r"(?:an|en|am|em)(?=[bcdfghjklmpqrstvwxz]|$)", "an", s)
    s = re.sub(r"(?:on|om)(?=[bcdfghjklmpqrstvwxz]|$)", "on", s)

    # Collapse repeated consecutive letters ('mm' -> 'm', 'll' -> 'l')
    s = re.sub(r"(.)\1+", r"\1", s)

    # Strip silent trailing French letters on longer keys
    if len(s) >= 6 and s[-1] in ("e", "s", "t", "d", "z"):
        s = s[:-1]
    return s


class PhoneticLexiconEngine:
    """
    Ultra-fast (< 1.5 ms) phonetic & contextual lexicon matcher covering:
      - All 1,025 Pokémon (French + English) from `pokemon_lexicon.json`
      - Kaona & Uppwind app ecosystems (compound prefix snapping)
      - Live Screen `ax_context` (UI Automation words currently visible on the user's monitor)
      - French/English tech, music production, VST & internet slang
    """

    def __init__(self) -> None:
        self.pokemon_fr: List[str] = []
        self.pokemon_en: List[str] = []
        self.pokemon_phonetic_map: Dict[str, str] = {}
        self.pokemon_lower_map: Dict[str, str] = {}
        self._load_pokemon_lexicon()

    def _load_pokemon_lexicon(self) -> None:
        if not POKEMON_JSON_PATH.exists():
            return
        try:
            data = json.loads(POKEMON_JSON_PATH.read_text(encoding="utf-8"))
            for entry in data:
                fr = (entry.get("fr") or "").strip()
                en = (entry.get("en") or "").strip()
                if fr:
                    self.pokemon_fr.append(fr)
                    self.pokemon_lower_map[fr.lower()] = fr
                    if len(fr) >= 5 and fr.lower() not in COMMON_FRENCH_STOPWORDS:
                        pk = phonetic_fr_key(fr)
                        if len(pk) >= 4:
                            self.pokemon_phonetic_map[pk] = fr
                if en:
                    self.pokemon_en.append(en)
                    self.pokemon_lower_map[en.lower()] = en
                    if len(en) >= 5 and en.lower() not in COMMON_FRENCH_STOPWORDS:
                        pk_en = phonetic_fr_key(en)
                        if len(pk_en) >= 4 and pk_en not in self.pokemon_phonetic_map:
                            self.pokemon_phonetic_map[pk_en] = en
        except Exception:
            pass

    def fix_brand_compounds_and_context(
        self,
        text: str,
        win_info: Optional[Dict[str, Any]] = None,
        ax_context: Optional[List[str]] = None,
    ) -> Tuple[str, List[str]]:
        """
        Deterministically fixes:
          1. 'Kaona <Approx>' -> canonical 'Kaona <SubApp>' (e.g. 'Kaona Sampo' -> 'Kaona Sample', 'Carina Player' -> 'Kaona Player')
          2. 'Uppwind <Approx>' -> canonical 'Uppwind <SubApp>'
          3. Context-aware disambiguations:
             - 'Worksheet' -> 'Worktree' when in Claude / Antigravity / VS Code / Git context
             - 'CloudCode' / 'Cloud Code' -> 'Claude Code'
        Returns (corrected_text, list_of_applied_fixes).
        """
        if not text:
            return text, []

        out = text
        applied: List[str] = []
        win_info = win_info or {}
        ax_list = ax_context or []
        app_haystack = f"{win_info.get('app_name', '')} {win_info.get('window_title', '')} {' '.join(ax_list)}".lower()

        # 0. Normalize "Kaonaya" ("Kaona Ya", "Kaona ya", "Kaona Ia", "Chaona, ja", "Kona Ya", "Kaonaia")
        #    before generic "Kaona <SubApp>" rules
        out_k = re.sub(
            r"\b(?:Kaona|Kona|Carina|Kahona|Kawona|Chaona)\s*[,.-]?\s*(?:Ya|Ia|Ja)\b|\bKaonaia\b|\bKaonaya\s*Ya\b",
            "Kaonaya",
            out,
            flags=re.IGNORECASE,
        )
        if out_k != out:
            out = out_k
            applied.append("Kaonaya")

        # 1. Normalize phonetic variants of "Kaona" before a capitalized or known sub-app word
        def _repl_kaona_compound(m: re.Match) -> str:
            prefix = m.group(1)
            word1 = m.group(2)
            word2 = m.group(3) or ""
            w1_low = word1.lower()
            if w1_low in FRENCH_GRAMMAR_NON_SUBAPPS or w1_low in COMMON_FRENCH_STOPWORDS:
                return f"Kaona {word1}" + (f" {word2}" if word2 else "")
            candidate_two = f"{word1} {word2}".strip() if word2 else word1

            # Check two-word subapp first (e.g. "Player Desktop", "Video Player")
            if word2:
                for sub in KAONA_SUBAPPS:
                    if " " in sub:
                        ratio = difflib.SequenceMatcher(None, candidate_two.lower(), sub.lower()).ratio()
                        p_ratio = difflib.SequenceMatcher(None, phonetic_fr_key(candidate_two), phonetic_fr_key(sub)).ratio()
                        if ratio >= 0.72 or p_ratio >= 0.80:
                            applied.append(f"Kaona {sub}")
                            return f"Kaona {sub}"

            # Check single-word subapp (e.g. "Sampo" -> "Sample", "Darcrum" -> "Darkroom", "Flot" -> "Flow")
            best_sub = None
            best_score = 0.0
            for sub in KAONA_SUBAPPS:
                if " " in sub:
                    continue
                r1 = difflib.SequenceMatcher(None, w1_low, sub.lower()).ratio()
                r2 = difflib.SequenceMatcher(None, phonetic_fr_key(word1), phonetic_fr_key(sub)).ratio()
                score = max(r1, r2)
                if score > best_score:
                    best_score = score
                    best_sub = sub

            if best_sub and best_score >= 0.66:
                applied.append(f"Kaona {best_sub}")
                return f"Kaona {best_sub}" + (f" {word2}" if word2 else "")

            # If prefix itself was 'Kaona', keep it
            if prefix.lower() == "kaona":
                return m.group(0)
            return m.group(0)

        out = re.sub(
            r"\b(Kaona|Kona|Carina|Kahona|Kawona)\s+([A-Za-zÀ-ÿ0-9]+)(?:\s+(Desktop|Player))?\b",
            _repl_kaona_compound,
            out,
            flags=re.IGNORECASE,
        )

        # 2. Normalize "Uppwind <SubApp>" compounds
        def _repl_uppwind_compound(m: re.Match) -> str:
            word1 = m.group(2)
            word2 = m.group(3) or ""
            w1_low = word1.lower()
            if w1_low in FRENCH_GRAMMAR_NON_SUBAPPS or w1_low in COMMON_FRENCH_STOPWORDS:
                return f"Uppwind {word1}" + (f" {word2}" if word2 else "")
            for sub in UPPWIND_SUBAPPS:
                if " " not in sub:
                    score = max(
                        difflib.SequenceMatcher(None, word1.lower(), sub.lower()).ratio(),
                        difflib.SequenceMatcher(None, phonetic_fr_key(word1), phonetic_fr_key(sub)).ratio(),
                    )
                    if score >= 0.72:
                        res = f"Uppwind {sub}"
                        if word2:
                            for mod in ("Advanced", "Atelier"):
                                if difflib.SequenceMatcher(None, word2.lower(), mod.lower()).ratio() >= 0.72:
                                    res += f" {mod}"
                                    break
                            else:
                                res += f" {word2}"
                        applied.append(res)
                        return res
            return f"Uppwind {word1}" + (f" {word2}" if word2 else "")

        out = re.sub(
            r"\b(Uppwind|Upwind|Up-wind|Up\s+wind)\s+([A-Za-zÀ-ÿ0-9]+)(?:\s+(Advanced|Atelier))?\b",
            _repl_uppwind_compound,
            out,
            flags=re.IGNORECASE,
        )

        # 3. Context-aware disambiguations (developer workflow)
        # 3a. "CloudCode" / "Cloud Code" -> "Claude Code"
        if re.search(r"\bCloud\s*Code\b", out, flags=re.IGNORECASE):
            out = re.sub(r"\bCloud\s*Code\b", "Claude Code", out, flags=re.IGNORECASE)
            applied.append("Claude Code")

        # 3b. "Worksheet" -> "Worktree" when in Claude / Antigravity / VS Code / Git / coding context
        is_dev_ctx = any(k in app_haystack or k in out.lower() for k in ("claude", "antigravity", "code", "git", "uppwind", "kaona", "branche", "conversation"))
        if is_dev_ctx and re.search(r"\b`?Worksheet`?\b", out, flags=re.IGNORECASE):
            out = re.sub(r"\b(`?)Worksheet(`?)\b", r"\1Worktree\2", out, flags=re.IGNORECASE)
            applied.append("Worktree")

        # 3d-bis. Exact technical & French speech patterns:
        speech_pattern_rules = [
            (r"\bslash\s+(atelier|visuals|roadmap|studio|admin|api|login)\b", r"/\1", "/route"),
            (r"\b(page|changer|adresse|lien)\s+du\s+RL\b", r"\1 d'URL", "d'URL"),
            (r"\bl'orb\b", "l'orbe", "l'orbe"),
            (r"\bs'accade(nt|r|s)?\b", r"saccade\1", "saccade"),
            (r"\bqu'on\s+seigne\b", "qu'on scinde", "qu'on scinde"),
            (r"\bseigner\s+(ça|cela|le|la|les)\s+en\s+deux\b", r"scinder \1 en deux", "scinder en deux"),
            (r"\bIOS\b", "iOS", "iOS"),
            (r"\bMac\s+OS\b", "macOS", "macOS"),
            (r"\bjavascript\b", "JavaScript", "JavaScript"),
            (r"\bGoogle\s+(?:et\s+)?AI\s+Pro\b", "Google AI Pro", "Google AI Pro"),
            (r"\bGoogle\s+(?:et\s+)?AI\s+Studio\b", "Google AI Studio", "Google AI Studio"),
            (r"\bM-dash\b", "—", "—"),
            (r"\bDancing\s+man\s+emoji\.?", "💃", "💃"),
        ]
        for pat, rep, label in speech_pattern_rules:
            out_new = re.sub(pat, rep, out, flags=re.IGNORECASE)
            if out_new != out:
                out = out_new
                applied.append(label)

        # 3d. Match against live screen `ax_context` proper nouns (e.g. app, plugin or project names shown on screen)
        if ax_list:
            for ax_term in ax_list:
                ax_clean = ax_term.strip()
                ax_low = ax_clean.lower()
                if (
                    len(ax_clean) < 5
                    or " " in ax_clean
                    or ax_low in COMMON_FRENCH_STOPWORDS
                    or ax_low.endswith(("ment", "tion", "sion", "age", "ure", "ance", "ence", "ique", "isme"))
                ):
                    continue
                ax_pk = phonetic_fr_key(ax_clean)
                if len(ax_pk) < 4:
                    continue

                def _replace_ax_approx(m: re.Match) -> str:
                    tok = m.group(0)
                    tok_low = tok.lower()
                    if tok_low in COMMON_FRENCH_STOPWORDS or tok == ax_clean:
                        return tok
                    if tok_low == ax_low:
                        return ax_clean
                    # Never overwrite a French 3rd-person plural verb (-ent) or past participle with a different word
                    if tok_low.endswith(("ent", "ons", "ez", "ait", "aient")) and not ax_low.endswith(("ent", "ons", "ez", "ait", "aient")):
                        return tok
                    tok_pk = phonetic_fr_key(tok)
                    if tok_pk == ax_pk or (
                        len(tok) >= 5
                        and abs(len(tok) - len(ax_clean)) <= 1
                        and difflib.SequenceMatcher(None, tok_low, ax_low).ratio() >= 0.84
                    ):
                        applied.append(ax_clean)
                        return ax_clean
                    return tok

                out = re.sub(r"\b[A-Za-zÀ-ÿ]{5,}\b", _replace_ax_approx, out)

        # 3e. Context-Aware Workspace File & Symbol Auto-Resolver (Antigravity / VS Code / Cursor / Claude / Terminal)
        try:
            from ..shared.workspace import get_workspace_file_index

            file_map, _ = get_workspace_file_index(win_info)
        except Exception:
            file_map = {}

        # Match spoken "<word1> [word2] point <ext>" -> exact workspace filename or formatted filename
        def _resolve_spoken_ext(m: re.Match) -> str:
            lead_prep = m.group(1) or ""
            raw_stem = m.group(2).strip()
            ext = m.group(3).lower()
            # Avoid taking a French preposition/article inside raw_stem if 2 words were captured
            parts = raw_stem.split()
            while len(parts) > 1 and parts[0].lower() in (
                "dans", "sur", "le", "la", "du", "de", "fichier", "composant", "module", "script", "pour", "avec"
            ):
                lead_prep = (lead_prep + " " + parts.pop(0)).strip() + " "
            stem_clean = " ".join(parts)
            norm = re.sub(r"[^a-z0-9]", "", stem_clean.lower())
            if not norm:
                return m.group(0)

            exact = file_map.get(f"{norm}.{ext}") or file_map.get(norm)
            if exact and exact.lower().endswith(f".{ext}"):
                applied.append(exact)
                return f"{lead_prep}{exact}"

            # Fuzzy match against workspace files of the same extension
            best_fname = None
            best_score = 0.0
            for k, fname in file_map.items():
                if k.endswith(f".{ext}"):
                    k_stem = k[: -(len(ext) + 1)]
                    score = difflib.SequenceMatcher(None, norm, k_stem).ratio()
                    if score > best_score:
                        best_score = score
                        best_fname = fname
            if best_fname and best_score >= 0.78:
                applied.append(best_fname)
                return f"{lead_prep}{best_fname}"

            # Fallback formatting when file is not in index
            if ext in ("tsx", "jsx") and len(parts) >= 1:
                pascal = "".join(p.capitalize() for p in parts)
                res = f"{pascal}.{ext}"
            elif ext == "py" and len(parts) > 1:
                res = "_".join(p.lower() for p in parts) + f".{ext}"
            elif len(parts) > 1:
                res = "-".join(p.lower() for p in parts) + f".{ext}"
            else:
                res = f"{parts[0]}.{ext}"
            applied.append(res)
            return f"{lead_prep}{res}"

        out = re.sub(
            r"(\b(?:dans|sur|fichier|composant|module|script)\s+)?\b([A-Za-z0-9_-]+(?:\s+[A-Za-z0-9_-]+)?)\s+(?:point|dot|\.)\s*(tsx|ts|py|mjs|cjs|js|jsx|css|json|md|swift|kt|sql|sh|ps1)\b",
            _resolve_spoken_ext,
            out,
            flags=re.IGNORECASE,
        )

        # Match explicit multi-word component/module references ("dans floating pill", "le composant floating pill", "dans llm polish")
        # Never overwrite known Kaona/Uppwind/software brand names ("dans Kaona Player" -> NEVER "dans kaonaPlayer.md"!)
        if file_map:
            _protected_brand_norms = {
                "kaonaspeech", "kaonaflow", "kaonaplayer", "kaonavideo", "kaonamusic",
                "kaonacapture", "kaonawheel", "kaonadarkroom", "kaonalens", "kaonasample",
                "kaonacreate", "kaonapdf", "kaonaos", "kaonacinema", "kaonareel", "kaonakeys",
                "uppwindstudio", "uppwindos", "uppwindlink", "uppwindrecords", "uppwindpacks",
                "claudecode", "flstudio", "davinciresolve", "pogosphere",
            }

            def _resolve_component_ref(m: re.Match) -> str:
                prefix = m.group(1)
                w1 = m.group(2)
                w2 = m.group(3)
                norm2 = re.sub(r"[^a-z0-9]", "", f"{w1}{w2}".lower())
                if norm2 in _protected_brand_norms:
                    return m.group(0)
                if norm2 in file_map and len(norm2) >= 7:
                    target = file_map[norm2]
                    # Generic prepositions ("dans", "sur", "regarde") must never silently turn prose into .md/.json docs
                    if prefix.lower() in ("dans", "sur", "regarde") and target.lower().endswith((".md", ".json", ".txt")):
                        return m.group(0)
                    applied.append(target)
                    return f"{prefix} {target}"
                return m.group(0)

            out = re.sub(
                r"\b(dans|sur|fichier|composant|module|script|regarde)\s+([A-Za-z]{3,14})\s+([A-Za-z]{3,14})\b",
                _resolve_component_ref,
                out,
                flags=re.IGNORECASE,
            )

        # 3f. Spoken Emoji Dictation ("sweat smile emoji" -> 😅, "smiley emoji" -> 😊, "sunglasses emoji" -> 😎)
        out, emoji_matches = replace_spoken_emojis(out)
        if emoji_matches:
            applied.extend(emoji_matches)

        return out, applied

    def scan_phonetic_candidates(
        self,
        text: str,
        low_conf_words: Optional[List[str]] = None,
        ax_context: Optional[List[str]] = None,
        win_info: Optional[Dict[str, Any]] = None,
    ) -> Tuple[str, List[str]]:
        """
        Scans `text` for:
          1. Exact/near-exact Pokémon names (FR & EN) and Pokémon GO / Slang terms, fixing casing or close phonetic typos.
          2. Multi-word phonetic approximations of Pokémon names or `ax_context` words (e.g. 'drap au feu' -> 'Dracaufeu',
             'en fait nos vies' -> 'Amphinobi'), returning both updated text (for high-confidence matches) and a compact
             list of `phonetic_hints` to inject into the LLM prompt (Dynamic Phonetic RAG).
        """
        if not text:
            return text, []

        out = text
        hints: List[str] = []
        low_conf_set = {w.strip(".,!?;:()\"'").lower() for w in (low_conf_words or []) if w}
        win_info = win_info or {}
        ax_list = ax_context or []
        haystack = f"{text} {win_info.get('window_title', '')} {' '.join(ax_list)}".lower()

        is_pokemon_context = any(
            k in haystack
            for k in (
                "pokémon", "pokemon", "pogo", "pogosphere",
                "pokéstop", "pokédex", "shiny", "hundo", "shundo", "raid", "arène",
                "dresseur", "capturer", "évoluer", "dynamax", "gigamax",
            )
        )

        # 1. Check single words & 2-word / 3-word windows for phonetic Pokémon or Slang matches
        tokens = re.findall(r"\b[A-Za-zÀ-ÿ0-9'-]+\b", out)
        n = len(tokens)

        # Check 1-word exact or close Pokémon / Slang matches
        for tok in tokens:
            t_low = tok.lower()
            if t_low in COMMON_FRENCH_STOPWORDS or t_low in SLANG_AND_TECH_LEXICON or len(t_low) < 5:
                if t_low in SLANG_AND_TECH_LEXICON:
                    canon_s = SLANG_AND_TECH_LEXICON[t_low]
                    if tok != canon_s and t_low not in ("worksheet",):
                        out = re.sub(rf"\b{re.escape(tok)}\b", canon_s, out)
                continue

            # Exact Pokémon name (fix capitalization, e.g. 'dracaufeu' -> 'Dracaufeu', 'alakazam' -> 'Alakazam')
            if t_low in self.pokemon_lower_map:
                canon = self.pokemon_lower_map[t_low]
                if tok != canon:
                    out = re.sub(rf"\b{re.escape(tok)}\b", canon, out)
                hints.append(f'"{tok}" = "{canon}" (Pokémon)')
                continue

            # Phonetic match on single unknown/low-confidence or capitalized word
            t_pk = phonetic_fr_key(tok)
            if len(t_pk) >= 4:
                canon = self.pokemon_phonetic_map.get(t_pk)
                if not canon and is_pokemon_context and (tok[0].isupper() or t_low in low_conf_set):
                    close_pks = difflib.get_close_matches(t_pk, self.pokemon_phonetic_map.keys(), n=1, cutoff=0.86)
                    if close_pks:
                        canon = self.pokemon_phonetic_map[close_pks[0]]
                if canon:
                    sim = difflib.SequenceMatcher(None, t_low, canon.lower()).ratio()
                    if (is_pokemon_context or (t_pk in self.pokemon_phonetic_map and sim >= 0.82)) and sim >= 0.76:
                        out = re.sub(rf"\b{re.escape(tok)}\b", canon, out)
                        hints.append(f'"{tok}" -> "{canon}" (Pokémon)')

        # Check 2-gram and 3-gram phonetic collisions for Pokémon names (e.g. "drap au feu" -> "Dracaufeu")
        for span in (3, 2):
            for i in range(n - span + 1):
                chunk_tokens = tokens[i : i + span]
                phrase = " ".join(chunk_tokens)
                p_low = phrase.lower()
                if p_low in SLANG_AND_TECH_LEXICON:
                    canon_slang = SLANG_AND_TECH_LEXICON[p_low]
                    if canon_slang != phrase:
                        out = re.sub(rf"\b{re.escape(phrase)}\b", canon_slang, out, flags=re.IGNORECASE)
                    continue

                pk = phonetic_fr_key(phrase)
                if len(pk) >= 6 and pk in self.pokemon_phonetic_map:
                    canon_poke = self.pokemon_phonetic_map[pk]
                    # Only auto-replace multi-word French into a Pokémon if in Pokémon context or contains a low-confidence word;
                    # otherwise provide it as a phonetic hint to the LLM!
                    has_low_conf = any(ct.lower() in low_conf_set for ct in chunk_tokens)
                    if is_pokemon_context or has_low_conf:
                        out = re.sub(rf"\b{re.escape(phrase)}\b", canon_poke, out, flags=re.IGNORECASE)
                    hints.append(f'"{phrase}" (phonétique) -> "{canon_poke}" (Pokémon)')

        # Deduplicate hints while preserving order
        seen: Set[str] = set()
        unique_hints: List[str] = []
        for h in hints:
            if h not in seen:
                seen.add(h)
                unique_hints.append(h)

        return out, unique_hints[:8]

    def apply_user_dictionary_phonetic(
        self,
        text: str,
        dictionary_items: Optional[List[Dict[str, Any]]] = None,
    ) -> Tuple[str, List[str]]:
        """
        Matches 1-word phonetic approximations (e.g. 'MATIS', 'Matis' -> 'Mathis')
        and 2-word split compounds (e.g. 'Kaona Ya', 'Kona Ya' -> 'Kaonaya') against all
        proper nouns and custom terms in the user's active dictionary.
        """
        if not text or not dictionary_items:
            return text, []

        phon_to_canon: Dict[str, str] = {}
        exact_dict_words_low: Set[str] = {"kaona", "uppwind"}
        for item in dictionary_items:
            if not item.get("is_active", 1):
                continue
            src = (item.get("source") or "").strip().lower()
            if src == "workspace_sync":
                continue
            word = (item.get("word") or "").strip()
            canon = (item.get("replacement") or word).strip()
            if canon and not item.get("replacement"):
                exact_dict_words_low.add(canon.lower())
            if not canon or " " in canon or len(canon) < 4:
                continue
            c_low = canon.lower()
            if c_low in COMMON_FRENCH_STOPWORDS or c_low in FRENCH_GRAMMAR_NON_SUBAPPS:
                continue
            if not (any(ch.isupper() for ch in canon) or src in ("manual", "auto_learn")):
                continue
            pk_c = phonetic_fr_key(canon)
            if len(pk_c) >= 4:
                phon_to_canon[pk_c] = canon
            if word and len(word) >= 4:
                pk_w = phonetic_fr_key(word)
                if len(pk_w) >= 4 and pk_w not in phon_to_canon:
                    phon_to_canon[pk_w] = canon

        if not phon_to_canon:
            return text, []

        out = text
        matched: List[str] = []

        # 1. Sliding 2-word split compound pass (e.g. "Kaona Ya" -> "Kaonaya", even after another word like "l'écrire Kaona Ya")
        word_spans = list(re.finditer(r"\b[A-Za-zÀ-ÿ]{2,16}\b", out))
        if len(word_spans) >= 2:
            replacements_2w: List[Tuple[int, int, str]] = []
            idx = 0
            while idx < len(word_spans) - 1:
                m1 = word_spans[idx]
                m2 = word_spans[idx + 1]
                between = out[m1.end() : m2.start()]
                if between in (" ", "  ", "-"):
                    w1, w2 = m1.group(0), m2.group(0)
                    w1_l, w2_l = w1.lower(), w2.lower()
                    if not (
                        (w1_l in FRENCH_GRAMMAR_NON_SUBAPPS or w1_l in COMMON_FRENCH_STOPWORDS)
                        and (w2_l in FRENCH_GRAMMAR_NON_SUBAPPS or w2_l in COMMON_FRENCH_STOPWORDS)
                    ):
                        comb = f"{w1}{w2}"
                        pk = phonetic_fr_key(comb)
                        canon = phon_to_canon.get(pk)
                        if canon and len(pk) >= 5:
                            sim = difflib.SequenceMatcher(None, comb.lower(), canon.lower()).ratio()
                            if sim >= 0.72:
                                replacements_2w.append((m1.start(), m2.end(), canon))
                                matched.append(canon)
                                idx += 2
                                continue
                idx += 1
            for s_pos, e_pos, rep_c in reversed(replacements_2w):
                out = out[:s_pos] + rep_c + out[e_pos:]

        # 2. Check 1-word phonetic approximations (e.g. "MATIS", "Matis" -> "Mathis")
        def _repl_one_word(m: re.Match) -> str:
            tok = m.group(0)
            t_low = tok.lower()
            if (
                t_low in exact_dict_words_low
                or t_low in COMMON_FRENCH_STOPWORDS
                or t_low in FRENCH_GRAMMAR_NON_SUBAPPS
                or t_low.endswith(("ent", "ons", "ez", "ait", "aient", "ment", "tion", "sion"))
            ):
                return tok
            pk = phonetic_fr_key(tok)
            if len(pk) < 4:
                return tok
            canon = phon_to_canon.get(pk)
            if canon:
                if tok == canon:
                    return tok
                sim = difflib.SequenceMatcher(None, t_low, canon.lower()).ratio()
                if sim >= 0.65:
                    matched.append(canon)
                    return canon
            # Also check close capitalized proper-noun approximations (e.g. "Matis" when capitalized)
            if tok[0].isupper() and len(tok) >= 4:
                best_c = None
                best_sc = 0.0
                for cand_pk, cand_canon in phon_to_canon.items():
                    if (
                        cand_pk[:2] != pk[:2]
                        or abs(len(tok) - len(cand_canon)) > 2
                        or abs(len(pk) - len(cand_pk)) > 1
                    ):
                        continue
                    c_sim = difflib.SequenceMatcher(None, t_low, cand_canon.lower()).ratio()
                    p_sim = difflib.SequenceMatcher(None, pk, cand_pk).ratio()
                    sc = max(c_sim, p_sim)
                    if sc > best_sc:
                        best_sc = sc
                        best_c = cand_canon
                if best_c and best_sc >= 0.82 and tok != best_c:
                    matched.append(best_c)
                    return best_c
            return tok

        out = re.sub(r"\b[A-Za-zÀ-ÿ]{4,24}\b", _repl_one_word, out)
        return out, matched


# Singleton instance
lexicon_engine = PhoneticLexiconEngine()
