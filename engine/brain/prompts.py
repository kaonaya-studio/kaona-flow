import re
from typing import Any, Dict, List, Optional, Tuple

from .lexicon import lexicon_engine


# French & English spoken hesitation fillers (including "uhh..", "euhh.", "umm...", "heu...", etc.)
FILLER_PATTERNS = [
    r"(?<![\w])(?:e+u+h+|h+e+u+|e+h+m+|u+h+|u+m+|h+u+m+|h+m+|m+h+|e+r+m+|b+a+h+|b+e+n+)(?![\w])[,\.\…\s]*",
    r"^(?:bon bah|bon ben)[,\.\…\s]+",
    r",\s*genre\s*,",
    # Oral trailing "quoi" before sentence-ending punctuation ("plusieurs utilisations quoi." -> "plusieurs utilisations.")
    r",?\s+\bquoi(?=\s*[\.\!\?])",
    # Remove hesitation ellipses ("...", "..", "…") before lowercase continuations ("pour... l'application" -> "pour l'application")
    r"(?:\.{2,}|…)\s+(?=[a-zàâäéèêëîïôöùûüç])",
    # Replace hesitation ellipses before uppercase words with a clean single period ("au cas où... Je" -> "au cas où. Je")
    (r"(?:\.{2,}|…)\s*(?=[A-ZÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ])", ". "),
    # Replace any remaining trailing ".." or "..." at end of text with a single "."
    (r"(?:\.{2,}|…)\s*$", "."),
]

# Spoken French stutter & oral syntax patterns (generic examples)
STUTTER_REPLACEMENTS = [
    (r"\bde\s+du\b", "du"),
    (r"\bde\s+des\b", "des"),
    (r"\ble\s+la\b", "la"),
    (r"\bla\s+le\b", "le"),
    (r"\bun\s+une\b", "une"),
    (r"\bune\s+un\b", "un"),
    # Spoken determiner + elided article collision ("sur le L'application" -> "sur l'application")
    (r"\b(?:le|la|les|un|une|du|des)\s+l'([A-Za-zÀ-ÿ]+)", lambda m: f"l'{m.group(1)[0].lower() + m.group(1)[1:]}"),
    # Spoken preposition hesitation restart ("le design de avec les bulles" -> "le design avec les bulles")
    (r"\bde\s+(avec|sans)\b", r"\1"),
    (r"\b(?:sur|avec)\s+(dans)\b", r"\1"),
    (r"\b(j'ai|tu\s+as|il\s+a|on\s+a)\s+recré\b", r"\1 recréé"),
    (r"\bcomme\s+ça\s+ça\b", "comme ça, ça"),
    (r"\brien\s+de\s+le\s+", "rien de "),
    # Contract 'de le' -> 'du' ONLY before known masculine nouns (never before infinitive verbs like 'de le faire')
    (
        r"\bde\s+le\s+(?=(?:côté|début|monde|serveur|site|projet|chantier|logiciel|programme|clavier|bouton|menu|fichier|dossier|mode|texte|titre|temps|moment|reste|genre|style|type|coup|fait)\b)",
        "du ",
    ),
    (r"\bdu\s+de\s+l'", "de l'"),
    (r"\bau\s+niveau\s+de\s+des\b", "au niveau des"),
    (r"\bce\s+tout-ci\b", "cet outil"),
    (r"\bEst-ce-que\b", "Est-ce que"),
    (r"\best-ce-que\b", "est-ce que"),
    (r"\btout\s+ce\s+leurs\b", "tous leurs"),
    (r"\ben\s+question\s+de\s+en\s+question\b", "en question"),
    (r"\bde\s+en\s+question\b", "en question"),
    (r"\bd'aller\s+à\s+nouveau\s+aller\s+", "d'aller à nouveau "),
    # Spoken non-elided prepositions/articles/pronouns split by micro-pause before French vowel-initial words
    (
        r"\bde\s+(ajout|avoir|aller|activer|afficher|apporter|apprendre|arriver|attendre|avancer|essayer|éviter|écouter|écrire|effacer|entrer|envoyer|être|expliquer|importer|inclure|indiquer|installer|intégrer|investiguer|imaginer|améliorer|annuler|appeler|arrêter|assurer|atteindre|augmenter|autoriser|ouvrir|oublier|obtenir|occuper|offrir|optimiser|organiser|utiliser)\b",
        lambda m: f"d'{m.group(1).lower()}",
    ),
    (
        r"\ble\s+(instrument|écran|outil|effet|élément|espace|endroit|exemple|enregistrement|historique|objet|onglet|ordinateur|avatar|artiste|article|audio|état|événement|éditeur|écosystème|utilisateur|univers)\b",
        lambda m: f"l'{m.group(1).lower()}",
    ),
    (
        r"\bla\s+(application|interface|option|idée|image|icône|action|erreur|étape|équipe|étoile|ambiance|architecture|animation|analyse|entièreté|autonomie|indépendance)\b",
        lambda m: f"l'{m.group(1).lower()}",
    ),
    (
        r"\b(me|te|se)\s+(adapter|habituer|assurer|expliquer|aider|envoyer|appeler|entendre|écouter|écrire|ouvrir|occuper|organiser|arrêter|installer|informer|intéresser|imaginer|inquiéter|oublier|obliger|offrir|utiliser)\b",
        lambda m: f"{m.group(1)[0]}'{m.group(2).lower()}",
    ),
    (r"(\b\d+\s*(?:Go|Mo|Ko|To|GB|MB))\s*,\s*de\b", r"\1 de"),
    (r"\btu\s+peux\s+tu\s+peux\b", "tu peux"),
    (r"\bil\s+y\s+a\s+il\s+y\s+a\b", "il y a"),
    (r"\bc'est\s+c'est\b", "c'est"),
    (r"\bje\s+suis\s+je\s+suis\b", "je suis"),
    (r"\bqu'on\s+qu'on\b", "qu'on"),
    (r"\bque\s+je\s+que\s+je\b", "que je"),
    (r"\bm'dash\b|\bm-dash\b", "—"),
    (r"\ba\s+reboot\b(?![éer])", "a rebooté"),
    (r"\bde\s+reboot\b(?![éer])", "de rebooter"),
    (r"\bqu'il\s+manque\s+aucune\b", "qu'il ne manque aucune"),
    # Spoken French grammar fixes
    (r"\bsi\s+il\b", "s'il"),
    (r"\bsi\s+ils\b", "s'ils"),
    (r"\bnouveau\s+effet\b", "nouvel effet"),
    (r"\bc'est\s+toi\s+qui\s+est\b", "c'est toi qui es"),
    (r"\bque\s+tu\s+ne\s+m'(as|aurais)\s+pas\s+encore\s+parlé\b", r"dont tu ne m'\1 pas encore parlé"),
    (
        r"\b(le\s+(?:premier\s+|deuxième\s+|second\s+|dernier\s+)?point|les\s+points|la\s+chose|les\s+choses|ce\s+point|le\s+sujet|l'idée|les\s+idées|le\s+problème|le\s+chantier|la\s+fonctionnalité)\s+que\s+(je|tu|il|elle|on)\s+((?:ne\s+)?(?:(?:me|te|lui|nous|vous)\s+|m'|t')?(?:ai|as|a|avais|avait|aurai|aurais|aurait)\s+(?:pas\s+(?:encore\s+)?|déjà\s+)?parlé)\b",
        r"\1 dont \2 \3",
    ),
    (r"\bnavigateur\s+browser\b", "navigateur"),
    (r"\bun\s+morceau\s+d'une\s+musique\b", "un morceau de musique"),
    (r"\bme\s+guider\s+comment\b", "me guider sur comment"),
    (r"\b(renseign(?:é|er|e|es))\s+comment\b", r"\1 sur comment"),
    (r"\bune\s+prompte?\b", "un prompt"),
    (r"\bla\s+prompte?\b", "le prompt"),
    (r"\bdes\s+promptes\b", "des prompts"),
    (r"\b(la|une|ma|ta|sa|cette|dernière|première)\s+dictation\b", r"\1 dictée"),
    (r"\b(les|des|mes|tes|ses|ces)\s+dictations\b", r"\1 dictées"),
    (r"\b([jldqnsmtcJLDQNSMTC]['’])\s+(?=[a-zàâäéèêëîïôöùûüçA-ZÀ-ÿ])", r"\1"),
    (r"\bj['’]ai\s+en\s+train\s+d([e'’])", r"je suis en train d\1"),
    (r"\b(?:tu\s+as|t['’]as)\s+en\s+train\s+d([e'’])", r"tu es en train d\1"),
    (r"\b(il|elle|on)\s+a\s+en\s+train\s+d([e'’])", r"\1 est en train d\2"),
    (r"\b(sans|avant|bien|pour|afin)\s+que\s+j['’]ai\b(?!\s+(?:eu|été|fait|dit|vu|pu|su|mis|pris)\b)", r"\1 que j'aie"),
    (r"\b(et\s+que|que)\s+sa\s+paramètre\b", r"\1 ça se paramètre"),
    (
        r"\b(mon\s+|ton\s+|son\s+|notre\s+|votre\s+|leur\s+|le\s+|la\s+|l['’]|un\s+|une\s+)([a-zàâäéèêëîïôöùûüç]{3,16})\s+avec\s+(?:le\s+|la\s+|l['’]|mon\s+|ton\s+|son\s+|un\s+|une\s+)\2\s+(?=avec\b)",
        r"\1\2 ",
    ),
    (r"\bsur\s+vitamin(é[es]?)\b", r"survitamin\1"),
    (r"\bl'option\s+1\s+survitaminé\b", "l'option 1 survitaminée"),
    (r"\bl'option\s+2\s+survitaminé\b", "l'option 2 survitaminée"),
    # Heal false mid-sentence periods placed by Whisper before lowercase prepositions ("de <ProperNoun>")
    # Never strip period before sentence openers like ". Du côté de", ". De plus", ". Par ailleurs"
    (r"\.\s+(de|du|des|pour|avec|dans|sur)\s+(?!(?:côté|plus|ailleurs|reste|coup|fait|suite)\b)(?=[a-zàâäéèêëîïôöùûüç])", r" \1 "),
]


MID_SENTENCE_LOWERCASE_WORDS_RE = re.compile(
    r"(?<=[A-Za-zÀ-ÿ0-9,;])\s+\b("
    r"Qui|Que|Qu'[a-zàâäéèêëîïôöùûüç]+|S'[a-zàâäéèêëîïôöùûüç]+|D'[a-zàâäéèêëîïôöùûüç]+|N'[a-zàâäéèêëîïôöùûüç]+|C'[a-zàâäéèêëîïôöùûüç]+|M'[a-zàâäéèêëîïôöùûüç]+|T'[a-zàâäéèêëîïôöùûüç]+|"
    r"Dont|Où|Lequel|Laquelle|Lesquels|Lesquelles|Duquel|Auquel|"
    r"Car|Mais|Ou|Et|Donc|Or|Ni|Alors|Comme|Si|Quand|Lorsque|Puisque|Parce|Quoique|Tandis|"
    r"Pendant|Depuis|Avant|Après|Sans|Avec|Pour|Dans|Sur|Sous|Vers|Chez|Par|Entre|Contre|Selon|Malgré|"
    r"Le|La|Les|L'[a-zàâäéèêëîïôöùûüç]+|Un|Une|Du|Des|Au|Aux|Ce|Cet|Cette|Ces|Mon|Ton|Son|Ma|Ta|Sa|Mes|Tes|Ses|Notre|Votre|Leur|Leurs|"
    r"Cela|Ça|Ceci|Tout|Toute|Tous|Toutes|Autre|Autres|Même|Mêmes|Quel|Quelle|Quels|Quelles|Chaque|Plusieurs|Certains|Certaines|Aucun|Aucune|"
    r"Est|Sont|Était|Étaient|Sera|Seront|Serait|Seraient|Soit|Soient|Étant|Été|Être|Avoir|Ai|As|Avons|Avez|Ont|Avait|Avaient|Aura|Aurait|"
    r"Peut|Peux|Peuvent|Pouvait|Pourrait|Puisse|Pouvoir|Veut|Veux|Voulait|Voudrais|Voudrait|Vouloir|Doit|Dois|Devrait|Devoir|Faut|Fallait|Faudrait|"
    r"Actuel|Actuelle|Actuels|Actuelles|Actuellement|Désormais|Maintenant|Aujourd'hui|Toujours|Jamais|Souvent|Parfois|Déjà|Encore|Aussi|Ainsi|Surtout|"
    r"Notamment|Vraiment|Justement|Simplement|Directement|Exactement|Complètement|Totalement|Entièrement|Seulement|Également|"
    r"Programme|Programmes|Logiciel|Logiciels|Application|Applications|Version|Versions|Lancer|Créé|Créée|Créer|Créés|Créées|"
    r"Mettre|Prendre|Voir|Dire|Savoir|Passer|Donner|Trouver|Parler|Utiliser|Fonctionner|Fonctionne|Continuer|Changer|Garder|Laisser|Rendre|"
    r"Venir|Revenir|Partir|Sortir|Entrer|Ouvrir|Fermer|Ajouter|Supprimer|Modifier|Corriger|Tester|Vérifier|Regarder|Chercher|Télécharger|Installer|Connecter|Connecté|Connectée|Sélectionner"
    r")(?![\w-])"
)


def _heal_mid_sentence_ellipses_and_caps(text: str) -> str:
    """
    Heals mid-sentence hesitation ellipses ('...'), false periods ('.'), and mid-sentence capital
    letters caused by pause boundaries or streamed chunks:
      - 'quand la dictée est terminée... Désormais.' -> 'quand la dictée est terminée désormais.'
      - 'sur la version... Actuelle' -> 'sur la version actuelle'
      - 'dans lequel... Lancer' -> 'dans lequel lancer'
      - 'de l'application. Kaona Video Player' -> 'de l'application Kaona Video Player'
      - '... Qui s'appelle toujours' -> ' qui s'appelle toujours'
      - 'comment fonctionne Le Programme logiciel' -> 'comment fonctionne le programme logiciel'
    """
    if not text:
        return text
    out = text

    # 1. Standalone Uppwind misrecognitions (skipping URLs/slugs/paths)
    out = re.sub(
        r"(?<![/\.\-_\\\w])(?:Upwind|Up\s+wind|Eupwind|Opwind|Appwind)(?![\.\-_/\w])",
        "Uppwind",
        out,
        flags=re.IGNORECASE,
    )

    # 2. Heal orphan single-word trailing adverbs separated by '...' or '.' at the end of a sentence
    out = re.sub(
        r"(?:\.{2,}|…|\.)\s+(Désormais|Maintenant|Actuellement|Aujourd'hui|Également|Aussi|Surtout|Notamment|Vraiment|Justement|Finalement)\s*([\.!\?]|$)",
        lambda m: f" {m.group(1).lower()}{m.group(2) or '.'}",
        out,
        flags=re.IGNORECASE,
    )

    # 2b. Heal single-word stutters separated by ellipses ("la... la... la version" -> "la version")
    out = re.sub(
        r"\b([A-Za-zÀ-ÿ]{2,})(?:\s*(?:\.{2,}|…)\s*\1\b)+(?:\s*(?:\.{2,}|…))?\s*",
        r"\1 ",
        out,
        flags=re.IGNORECASE,
    )

    # 2c. Heal orphan coordinating conjunctions followed by a period left after filler removal ("Et. J'aimerais" -> "Et j'aimerais")
    out = re.sub(
        r"(?:^|(?<=[\.\!\?]\s))\b(Et|Mais|Ou|Donc|Car|Puis|Alors|Sinon)\s*(?:\.{1,3}|…)\s+([A-ZÀ-ÿa-zà-ÿ]+)",
        lambda m: f"{m.group(1)} {m.group(2)[0].lower() + m.group(2)[1:] if not m.group(2).startswith(('Je', 'J\'', 'Tu', 'Il', 'On', 'Nous', 'Vous', 'Kaona', 'Uppwind', 'Claude', 'Google', 'Windows', 'Mac', 'iOS')) else (m.group(2)[0].lower() + m.group(2)[1:] if m.group(2).startswith(('Je', 'J\'', 'Tu', 'Il', 'On', 'Nous', 'Vous')) else m.group(2))}",
        out,
    )

    # 3. Heal '...' or '.' after incomplete grammatical heads (prepositions, determiners, relatives, auxiliaries)
    out = re.sub(
        r"\b(de|du|des|à|au|aux|dans|sur|sous|pour|avec|sans|vers|chez|par|en|entre|contre|depuis|pendant|"
        r"le|la|les|un|une|mon|ton|son|ma|ta|sa|mes|tes|ses|notre|votre|leur|leurs|ce|cet|cette|ces|"
        r"qui|que|dont|où|lequel|laquelle|lesquels|lesquelles|duquel|auquel|"
        r"et|ou|mais|car|donc|comme|si|quand|lorsque|puisque|parce|"
        r"est|sont|était|sera|soit|a|ont|peut|peux|veux|veut|faut|va|vais)\s*(?:\.{2,}|…|\.)\s+([A-Za-zÀ-ÿ0-9']+)",
        lambda m: f"{m.group(1)} {m.group(2)[0].lower() + m.group(2)[1:] if m.group(2) not in ('Kaona', 'Uppwind', 'Windows', 'Mac', 'iOS', 'iPhone', 'Android', 'Claude', 'Antigravity') else m.group(2)}",
        out,
        flags=re.IGNORECASE,
    )

    # 4. Heal '...' or '.' after nouns like 'la version', 'l'application', 'le logiciel', 'le programme' before their modifier/name
    out = re.sub(
        r"\b(la\s+version|cette\s+version|une\s+version|le\s+mode|l'application|le\s+logiciel|le\s+programme|le\s+serveur|le\s+site)\s*(?:\.{2,}|…|\.)\s+"
        r"(Actuel(?:le)?s?|Finale?s?|Locale?s?|Mobile|Desktop|Web|Windows|Mac|iOS|iPhone|Android|Kaona|Uppwind)\b",
        lambda m: f"{m.group(1)} {m.group(2).lower() if m.group(2).lower().startswith(('actuel', 'final', 'local')) else m.group(2)}",
        out,
        flags=re.IGNORECASE,
    )

    # 5. Heal mid-sentence '...' before continuation words (relatives, conjunctions, determiners, common verbs/adjectives)
    out = re.sub(
        r"(?:\.{2,}|…)\s+(?=(?:Qui|Que|Qu'|Dont|Où|Lequel|Laquelle|Car|Parce|Puisque|Lorsque|Quand|Comme|Si|Alors|Soit|"
        r"Pour|Avec|Sans|Dans|Sur|Sous|Vers|Chez|Par|En|À|Au|Aux|De|Du|Des|Et|Ou|Mais|Donc|"
        r"Le|La|Les|L'|Un|Une|Mon|Ton|Son|Notre|Votre|Leur|Leurs|Ce|Cet|Cette|Ces|"
        r"Actuel|Actuelle|Lancer|Créé|Créée|Créer|Programme|Logiciel|Application)\b)",
        " ",
        out,
        flags=re.IGNORECASE,
    )

    # 6. Lowercase mid-sentence capitalized French grammar/common words (run twice for 2-word sequences like "Le Programme")
    for _ in range(2):
        out = MID_SENTENCE_LOWERCASE_WORDS_RE.sub(lambda m: " " + m.group(1)[0].lower() + m.group(1)[1:], out)

    # 7. Insert missing period when a capitalized new-sentence starter ("Je te laisse...", "J'aimerais...", "Est-ce que...", "Dis-moi...")
    # directly follows a non-conjunction/non-pronoun word or version string without punctuation (e.g. "V4.4212.0 Est-ce que", "Kaona Music Player Je te laisse")
    out = re.sub(
        r"(?<![\.\!\?,;:\n—\-])\b(?!(?:que|si|quand|comme|où|dont|car|mais|et|ou|donc|puisque|lorsque|alors|sinon)\b)"
        r"([A-Za-zÀ-ÿ0-9]{2,}|\d+)\s+(?=(?:Je\s+(?:te|me|le|la|les|lui|leur|ne|suis|vais|veux|voudrais|peux|pense|trouve|vois|laisse|crois)\b|J'ai\b|J'aimerais\b|Est-ce\s+qu|Pourquoi\b|Dis-moi\b|Propose-moi\b|N'hésite\s+pas\b))",
        r"\1. ",
        out,
    )

    return out


def _harmonize_tutoiement_imperatives(text: str) -> str:
    """
    In French speech, 'essaie'/'essayez', 'n'hésite'/'n'hésitez', 'donnez'/'donne', 'sachez'/'sache' are
    homophones or near-homophones and Whisper frequently transcribes '-ez' even when the speaker is using
    tutoiement ('si tu vois', 'propose-moi', 'tu peux', 'que tu cherches', 'je te laisse').
    When tutoiement markers are present and 'vous' is absent, harmonizes '-ez' imperatives to 2nd person singular.
    """
    if not text:
        return text
    has_tu = bool(
        re.search(
            r"\b(?:tu|ton|ta|tes|te|propose-moi|dis-moi|montre-moi|laisse-moi|fais-moi|donne-moi|aide-moi|explique-moi|Antigravity|Claude)\b|\bt'",
            text,
            flags=re.IGNORECASE,
        )
    )
    has_vous = bool(re.search(r"\b(?:vous|votre|vos)\b", text, flags=re.IGNORECASE))
    if not has_tu or has_vous:
        return text
    out = re.sub(
        r"\b(E|e)ssayez\b",
        lambda m: "Essaie" if m.group(1) == "E" else "essaie",
        text,
    )
    out = re.sub(
        r"\b(N|n)'hésitez\s+pas\b",
        lambda m: "N'hésite pas" if m.group(1) == "N" else "n'hésite pas",
        out,
    )
    out = re.sub(
        r"(?:^|(?<=[\.\!\?]\s))\b(Sachez)\s+qu",
        "Sache qu",
        out,
    )
    # Sentence-initial or post-comma imperative -ez before 'un/une/le/la/les/ce/cet/cette/ces/à' when in tutoiement
    imp_map = {
        "donnez": "donne",
        "commencez": "commence",
        "regardez": "regarde",
        "vérifiez": "vérifie",
        "ajoutez": "ajoute",
        "modifiez": "modifie",
        "corrigez": "corrige",
        "supprimez": "supprime",
        "utilisez": "utilise",
        "testez": "teste",
        "lancez": "lance",
    }

    def _fix_imp(m: re.Match) -> str:
        word = m.group(1)
        rep = imp_map.get(word.lower(), word)
        if word[0].isupper():
            rep = rep[0].upper() + rep[1:]
        return f"{m.group(0)[:len(m.group(0)) - len(word)]}{rep}"

    out = re.sub(
        r"(?:^|(?<=[\.\!\?,]\s)|(?<=enfin,\s))\b(Donnez|Commencez|Regardez|Vérifiez|Ajoutez|Modifiez|Corrigez|Supprimez|Utilisez|Testez|Lancez)\b(?=\s+(?:un|une|le|la|les|ce|cet|cette|ces|mon|ma|mes|à|de|bien|plutôt)\b)",
        _fix_imp,
        out,
        flags=re.IGNORECASE,
    )
    return out


# Curated set of French 1st-group (-er) verb stems where -er / -é / -ée / -és / -ées / -ez are homophones (/e/)
_FR_ER_VERB_STEMS = frozenset(
    {
        "activ", "désactiv", "réactiv", "connect", "déconnect", "reconnect", "confirm", "annul", "modifi",
        "corrig", "ajout", "supprim", "cré", "recré", "intégr", "implément", "test", "vérifi", "regard",
        "cherch", "recherch", "trouv", "retrouv", "donn", "redonn", "montr", "présent", "représent",
        "partag", "repartag", "envoy", "renvoy", "télécharg", "install", "désinstall", "réinstall",
        "lanc", "relanc", "démarr", "redémarr", "arrêt", "coup", "découp", "recoup", "ferm", "referm",
        "entam", "termin", "achev", "valid", "invalid", "appliqu", "répliqu", "expliqu", "indiqu",
        "communiqu", "cliqu", "sélectionn", "désélectionn", "fonctionn", "affich", "masqu", "cach",
        "chang", "échang", "remplac", "déplac", "plac", "espac", "effac", "trac", "forc", "renforc",
        "avanc", "annonc", "prononc", "utilis", "réutilis", "optimis", "personnalis", "customis",
        "synchronis", "organis", "réalis", "visualis", "actualis", "initialis", "finalis", "normalis",
        "stabilis", "automatis", "mémoris", "autoris", "favoris", "prioris", "génér", "régénér",
        "récupér", "libér", "accélér", "considér", "préfér", "gér", "suggér", "insér", "transfér",
        "repér", "espér", "opér", "amélior", "élabor", "collabor", "ignor", "explor", "import",
        "export", "apport", "rapport", "support", "comport", "transport", "filtr", "enregistr",
        "configur", "reconfigur", "structur", "mesur", "assur", "rassur", "captur", "dénatur", "satur",
        "compact", "contact", "impact", "détect", "affect", "inject", "projet", "rejet", "achet",
        "rachet", "jet", "complét", "interprét", "prêt", "répét", "inquiét", "respect", "inspect",
        "orient", "augment", "comment", "document", "expériment", "aliment", "tent", "invent", "chant",
        "plant", "mont", "remont", "démont", "compt", "racont", "édit", "évit", "invit", "limit",
        "imit", "hésit", "profit", "visit", "quitt", "flott", "not", "vot", "pilot", "écout", "dout",
        "coût", "goût", "jou", "rejou", "allou", "échou", "avou", "lou", "continu", "atténu", "évalu",
        "évolu", "attribu", "contribu", "distribu", "habitu", "situ", "effectu", "accentu", "diminu",
        "aid", "guid", "décid", "vid", "consolid", "accéd", "posséd", "succéd", "procéd", "demand",
        "recommand", "command", "gard", "sauvegard", "retard", "abord", "accord", "débord", "cod",
        "décod", "encod", "fond", "sonn", "positionn", "questionn", "mentionn", "fusionn",
        "redimensionn", "abandonn", "ordonn", "façonn", "tourn", "retourn", "contourn", "détourn",
        "parl", "reparl", "appel", "rappel", "épel", "renouvel", "révél", "mêl", "contrôl", "isol",
        "coll", "décoll", "recoll", "scroll", "roul", "déroul", "enroul", "écoul", "coul", "calcul",
        "manipul", "simul", "stimul", "formul", "reformul", "accumul", "circul", "bascul", "recul",
        "articul", "régul", "récapitul", "aim", "estim", "anim", "exprim", "imprim", "comprim",
        "allum", "rallum", "résum", "assum", "pens", "repens", "compens", "dépens", "laiss", "baiss",
        "abaiss", "cass", "pass", "dépass", "repass", "ramass", "travers", "vers", "renvers", "invers",
        "gliss", "liss", "pouss", "repouss", "prouv", "approuv", "lev", "relev", "élev", "soulev",
        "enlev", "rêv", "arriv", "dériv", "priv", "motiv", "archiv", "sauv", "lav", "grav", "fix",
        "mix", "index", "analys", "pos", "repos", "propos", "impos", "oppos", "suppos", "dispos",
        "expos", "compos", "décompos", "recompos", "transpos", "superpos", "caus", "us", "abus",
        "accus", "excus", "refus", "diffus", "amus", "os", "dos", "explos", "crois", "bris", "épuis",
        "maîtris", "gris", "vis", "avis", "divis", "improvis", "révis", "supervis", "march",
        "déclench", "enclench", "branch", "débranch", "rebranch", "tranch", "pench", "accroch",
        "décroch", "raccroch", "approch", "rapproch", "reproch", "touch", "retouch", "couch", "bouch",
        "débouch", "fâch", "lâch", "relâch", "tâch", "gâch", "arrach", "attach", "détach", "rattach",
        "empêch", "dépêch", "gagn", "regagn", "accompagn", "épargn", "soign", "éloign", "témoign",
        "sign", "assign", "désign", "consign", "soulign", "align", "enseign", "renseign", "régn",
        "imprégn", "veill", "réveill", "surveill", "travaill", "retravaill", "détaill", "taill",
        "habill", "brill", "grill", "gaspill", "fouill", "brouill", "embrouill", "débrouill",
        "verrouill", "déverrouill", "mouill", "conseill", "déconseill", "occup", "préoccup", "regroup",
        "group", "loup", "attrap", "rattrap", "échapp", "frapp", "tap", "retap", "mapp", "zapp",
        "stopp", "développ", "envelopp", "tromp", "estomp", "grimp", "stretch", "upload", "download",
        "boost", "debugg", "débugg", "reskinn", "patch", "reboot", "crash", "lagu", "masteris",
        "délégu", "navigu", "fatigu", "intrigu", "distingu", "conjugu", "dialogu", "investigu",
        "reconfectionn",
    }
)

# Stems whose feminine '-ée'/'-ées' form can also be a common noun after 'de'/'d''/'à' (e.g. 'd'entrée', 'd'arrivée', 'de pensée', 'de données', 'de durée', 'de tournée')
_FEM_NOUN_COLLISION_STEMS = frozenset(
    {"entr", "arriv", "pens", "donn", "tourn", "mont", "port", "all", "jet", "arm", "vis", "dict", "dur"}
)


def _fix_french_verb_endings_and_homophones(text: str) -> str:
    """
    Disambiguates spoken French homophone verb endings (-er vs -é / -ée / -és / -ées / -ez)
    and agreements based on syntactic context:
      1. Partitive/Attributive Past Participle ('avoir <NP> d'activé', 'quelque chose d'activé', 'rien de modifié'):
         - "malgré que j'ai le Bluetooth d'activer sur mon PC" -> "malgré que j'ai le Bluetooth d'activé sur mon PC"
      2. Preposition + Infinitive ('pour/sans/à/de/d' + [pronoun] + <verb>er'):
         - "la possibilité de confirmé ou annulé ou modifié" -> "la possibilité de confirmer ou annuler ou modifier"
      3. Modal / Semi-Auxiliary + Infinitive ('peux/peut/puisse/pourrait/veux/doit/va/faut/aimerais/laisse/fait + [adv/pron] + <verb>er'):
         - "que je puisse connecté mon VPN" -> "que je puisse connecter mon VPN"
      4. Coordinated Infinitive Chains ('<verb1>er ... ou/et <verb2>er'):
         - "de confirmer ou annulé ou modifié" -> "de confirmer ou annuler ou modifier"
      5. Auxiliary avoir/être + Past Participle ('j'ai activer' -> 'j'ai activé', 'elle est activer' -> 'elle est activée'):
         - Fixes -er/-ez after conjugated avoir/être + optional adverbs.
      6. Preceding COD Agreement ('les différents choix que j'ai faits', 'celles que je t'ai envoyées').
      7. Object Pronoun 'les' before verb + preposition ('les filtrés par date' -> 'les filtrer par date').
    """
    if not text:
        return text
    out = text

    # --- STEP 1: Partitive/Attributive Past Participle ('avoir <NP> d'activé', 'quelque chose d'activé', 'rien d'activé') ---
    # First clean stray comma after 'j'ai, ' / 'tu as, ' left by filler removal ("malgré que j'ai, euh... le Bluetooth" -> "malgré que j'ai le Bluetooth")
    out = re.sub(
        r"\b(j'ai|tu\s+as|il\s+a|elle\s+a|on\s+a|nous\s+avons|vous\s+avez|ils\s+ont|j'avais|il\s+avait)\s*,\s+(?=[A-ZÀ-ÿa-zà-ÿ])",
        r"\1 ",
        out,
        flags=re.IGNORECASE,
    )

    def _apply_partitive_past_participle(s: str) -> str:
        # 1a. "j'ai le Bluetooth d'activer sur mon PC" -> "j'ai le Bluetooth d'activé sur mon PC"
        def _repl_avoir_np_de(m: re.Match) -> str:
            stem = m.group(4)
            if stem.lower() not in _FR_ER_VERB_STEMS:
                return m.group(0)
            return f"{m.group(1)}{m.group(2)}{m.group(3)}{stem}é"

        s = re.sub(
            r"\b((?:j'ai|tu\s+as|il\s+a|elle\s+a|on\s+a|nous\s+avons|vous\s+avez|ils\s+ont|elles\s+ont|"
            r"j'avais|tu\s+avais|il\s+avait|on\s+avait|j'aurai|j'aurais|tu\s+aurais|il\s+aurait|on\s+aurait|"
            r"avoir|ayant|il\s+y\s+a|y\s+a|avec|sans)\s+)"
            r"((?:(?!(?:envie|besoin|peur|honte|raison|tort|hâte|le\s+temps|la\s+possibilité|l'impression|l'idée|l'intention|le\s+droit|le\s+choix|l'habitude|la\s+chance|le\s+malheur|intérêt)\b)[A-Za-zÀ-ÿ0-9'’-]+\s+){1,4}?)"
            r"(de\s+|d')([A-Za-zÀ-ÿ]{2,})er\b"
            r"(?!\s+(?:le|la|les|un|une|des|du|ce|cet|cette|ces|mon|ton|son|ma|ta|sa|mes|tes|ses|notre|votre|leur|leurs)\b)",
            _repl_avoir_np_de,
            s,
            flags=re.IGNORECASE,
        )

        # 1b. "quelque chose d'activer" / "rien d'activer" / "quoi que ce soit de modifier"
        def _repl_indef_de(m: re.Match) -> str:
            stem = m.group(3)
            if stem.lower() not in _FR_ER_VERB_STEMS:
                return m.group(0)
            return f"{m.group(1)}{m.group(2)}{stem}é"

        s = re.sub(
            r"\b((?:quelque\s+chose|rien|quoi\s+que\s+ce\s+soit|quelqu'un|personne|un\s+truc|pas\s+mal\s+de\s+choses|plein\s+de\s+choses)\s+)"
            r"(de\s+|d')([A-Za-zÀ-ÿ]{2,})er\b"
            r"(?!\s+(?:le|la|les|un|une|des|du|ce|cet|cette|ces|mon|ton|son|ma|ta|sa|mes|tes|ses|notre|votre|leur|leurs)\b)",
            _repl_indef_de,
            s,
            flags=re.IGNORECASE,
        )
        return s

    # --- STEP 2: Preposition + [negation/pronoun] + Infinitive (-er) ---
    def _repl_prep_inf(m: re.Match) -> str:
        prep_part = m.group(1)
        mid_part = m.group(2) or ""
        stem = m.group(3)
        ending = m.group(4)
        stem_l = stem.lower()
        if stem_l not in _FR_ER_VERB_STEMS:
            return m.group(0)
        # Do not convert feminine nouns like "d'entrée", "de données", "d'arrivée", "de durée", "de pensée"
        if ending.lower() in ("ée", "ées") and stem_l in _FEM_NOUN_COLLISION_STEMS and not mid_part.strip():
            return m.group(0)
        # Do not convert "de côté", "de marché", "de résumé", "de procédé"
        if stem_l in ("côt", "march", "résum", "procéd") and not mid_part.strip():
            return m.group(0)
        return f"{prep_part}{mid_part}{stem}er"

    out = re.sub(
        r"\b(pour\s+|sans\s+|afin\s+de\s+|afin\s+d'|avant\s+de\s+|avant\s+d'|au\s+lieu\s+de\s+|au\s+lieu\s+d'|"
        r"en\s+train\s+de\s+|en\s+train\s+d'|histoire\s+de\s+|histoire\s+d'|façon\s+de\s+|façon\s+d'|manière\s+de\s+|manière\s+d'|"
        r"possibilité\s+de\s+|possibilité\s+d'|capacité\s+de\s+|capacité\s+d'|envie\s+de\s+|envie\s+d'|besoin\s+de\s+|besoin\s+d'|"
        r"le\s+fait\s+de\s+|le\s+fait\s+d'|essayer\s+de\s+|essayer\s+d'|éviter\s+de\s+|éviter\s+d'|oublier\s+de\s+|oublier\s+d'|"
        r"continuer\s+de\s+|continuer\s+d'|continuer\s+à\s+|commencer\s+à\s+|aider\s+à\s+|servir\s+à\s+|arriver\s+à\s+|réussir\s+à\s+|"
        r"de\s+|d'|à\s+)"
        r"((?:(?:ne\s+pas|pas|plus|jamais|bien|mieux|tout|rien)\s+)?(?:(?:le|la|les|lui|leur|me|te|se|nous|vous|y|en)\s+|(?:l'|m'|t'|s')){0,2})"
        r"([A-Za-zÀ-ÿ]{2,})(é|ée|és|ées|ez)\b",
        _repl_prep_inf,
        out,
        flags=re.IGNORECASE,
    )

    # --- STEP 3: Modal / Semi-Auxiliary + [adverb/pronoun] + Infinitive (-er) ---
    def _repl_modal_inf(m: re.Match) -> str:
        modal_part = m.group(1)
        mid_part = m.group(2) or ""
        stem = m.group(3)
        if stem.lower() not in _FR_ER_VERB_STEMS:
            return m.group(0)
        return f"{modal_part}{mid_part}{stem}er"

    out = re.sub(
        r"\b((?:peux|peut|pouvons|pouvez|peuvent|pouvais|pouvait|pouvaient|pourrai|pourras|pourra|pourrons|pourrez|pourront|"
        r"pourrais|pourrait|pourrions|pourriez|pourraient|puisse|puisses|puissions|puissiez|puissent|pouvoir|"
        r"veux|veut|voulons|voulez|veulent|voulais|voulait|voulaient|voudrai|voudra|voudrais|voudrait|voudraient|veuille|veuillent|vouloir|"
        r"dois|doit|devons|devez|doivent|devais|devait|devaient|devrai|devra|devrais|devrait|devraient|doive|devoir|"
        r"sais|sait|savons|savez|savent|savais|savait|saurai|saura|saurais|saurait|"
        r"vais|vas|va|allons|allez|vont|allais|allait|allaient|aller|"
        r"faut|fallait|faudra|faudrait|"
        r"aimerais|aimerait|aimeraient|adorerais|adorerait|préférerais|préférerait|souhaiterais|souhaiterait|"
        r"laisse|laisses|laisser|fais|fait|faire)\s+)"
        r"((?:(?:bien|pas|plus|jamais|toujours|encore|déjà|aussi|même|vraiment|juste|peut-être|sûrement|probablement|"
        r"directement|facilement|simplement|rapidement|automatiquement|également|plutôt|tout|rien|mieux)\s+){0,2}"
        r"(?:(?:le|la|les|lui|leur|me|te|se|nous|vous|y|en)\s+|(?:l'|m'|t'|s')){0,2})"
        r"([A-Za-zÀ-ÿ]{2,})(é|ée|és|ées|ez)\b",
        _repl_modal_inf,
        out,
        flags=re.IGNORECASE,
    )

    # --- STEP 4: Coordinated Infinitive Chains ('<verb1>er ... ou/et <verb2>er') ---
    # Run 3 times so 3-or-4 verb chains ("de confirmer ou annuler ou modifier") convert completely
    def _repl_coord_inf(m: re.Match) -> str:
        v1_full = m.group(1)
        v1_stem = m.group(2)
        between = m.group(3) or ""
        conj = m.group(4)
        pron = m.group(5) or ""
        v2_stem = m.group(6)
        if v1_stem and v1_stem.lower() not in _FR_ER_VERB_STEMS:
            return m.group(0)
        if v2_stem.lower() not in _FR_ER_VERB_STEMS:
            return m.group(0)
        return f"{v1_full}{between}{conj}{pron}{v2_stem}er"

    for _ in range(3):
        out = re.sub(
            r"\b((?:([A-Za-zÀ-ÿ]{2,})er|lire|écrire|faire|voir|mettre|prendre|dire|savoir|pouvoir|vouloir|rendre|ouvrir|fermer|partir|sortir|venir|revenir|tenir|obtenir|choisir|finir|réussir|inclure|exclure|produire|construire|traduire|réduire))"
            r"((?:\s+(?!(?:qui|que|qu'|dont|où|car|parce|puisque|lorsque|quand|si|mais|donc|est|sont|a|ont|ai|as|avait|était)\b)[A-Za-zÀ-ÿ0-9'’-]+){0,3}?)"
            r"(\s+(?:ou|et|ni|puis)\s+(?:ou\s+|et\s+)?)"
            r"((?:(?:le|la|les|lui|leur|me|te|se|nous|vous|y|en)\s+|(?:l'|m'|t'|s'))?)"
            r"([A-Za-zÀ-ÿ]{2,})(?:é|ée|és|ées|ez)\b",
            _repl_coord_inf,
            out,
            flags=re.IGNORECASE,
        )

    # --- STEP 5: Re-apply Partitive/Attributive Past Participle ('j'ai le Bluetooth d'activé', 'quelque chose d'activé') ---
    out = _apply_partitive_past_participle(out)

    # --- STEP 6: Auxiliary avoir / être + [adverb] + Past Participle (-é / -ée / -és / -ées) ---
    def _repl_avoir_pp(m: re.Match) -> str:
        aux_part = m.group(1)
        adv_part = m.group(2) or ""
        stem = m.group(3)
        if stem.lower() not in _FR_ER_VERB_STEMS:
            return m.group(0)
        return f"{aux_part}{adv_part}{stem}é"

    out = re.sub(
        r"\b((?:j'ai|tu\s+as|il\s+a|elle\s+a|on\s+a|nous\s+avons|vous\s+avez|ils\s+ont|elles\s+ont|"
        r"j'avais|tu\s+avais|il\s+avait|elle\s+avait|on\s+avait|nous\s+avions|vous\s+aviez|ils\s+avaient|"
        r"j'aurai|tu\s+auras|il\s+aura|on\s+aura|j'aurais|tu\s+aurais|il\s+aurait|on\s+aurait|ils\s+auraient|"
        r"qu'il\s+ait|qu'elle\s+ait|qu'on\s+ait|que\s+j'aie|que\s+tu\s+aies|avoir|ayant|été|"
        r"m'a|t'a|l'a|nous\s+a|vous\s+a|leur\s+a|m'as|t'ai|m'avait|t'avait|l'avait|n'a|n'as|n'ai|n'ont|n'avait)\s+)"
        r"((?:(?:pas|plus|jamais|déjà|encore|bien|mal|très|trop|peu|assez|aussi|toujours|souvent|parfois|"
        r"récemment|directement|automatiquement|complètement|entièrement|totalement|vraiment|juste|peut-être|sûrement)\s+){0,2})"
        r"([A-Za-zÀ-ÿ]{2,})(?:er|ez)\b",
        _repl_avoir_pp,
        out,
        flags=re.IGNORECASE,
    )

    def _repl_etre_pp(m: re.Match) -> str:
        subj = (m.group(1) or "").strip().lower()
        aux = m.group(2)
        adv = m.group(3) or ""
        stem = m.group(4)
        if stem.lower() not in _FR_ER_VERB_STEMS:
            return m.group(0)
        aux_l = aux.strip().lower()
        suffix = "é"
        if subj in ("elles",) or (subj in ("la", "cette", "une", "ma", "ta", "sa") and aux_l in ("sont", "étaient", "seront", "seraient", "soient")):
            suffix = "ées"
        elif subj in ("elle", "la", "cette", "une", "ma", "ta", "sa"):
            suffix = "ée"
        elif subj in ("ils", "les", "ces", "des", "mes", "tes", "ses") or aux_l in ("sommes", "sont", "étaient", "seront", "seraient", "soient"):
            suffix = "és"
        prefix_subj = m.group(1) or ""
        return f"{prefix_subj}{aux}{adv}{stem}{suffix}"

    out = re.sub(
        r"\b(elle\s+|elles\s+|il\s+|ils\s+|on\s+|c'|ce\s+|qui\s+)?"
        r"((?:suis|es|est|sommes|êtes|sont|étais|était|étions|étiez|étaient|serai|seras|sera|serons|serez|seront|"
        r"serais|serait|serions|seriez|seraient|sois|soit|soyons|soyez|soient|être|étant)\s+)"
        r"((?:(?:pas|plus|jamais|déjà|encore|bien|mal|très|trop|peu|assez|aussi|toujours|souvent|parfois|"
        r"récemment|directement|automatiquement|complètement|entièrement|totalement|vraiment|juste|peut-être|sûrement|tout\s+le\s+temps)\s+){0,2})"
        r"([A-Za-zÀ-ÿ]{2,})(?:er|ez)\b",
        _repl_etre_pp,
        out,
        flags=re.IGNORECASE,
    )

    # --- STEP 6b: Feminine singular agreement after 'elle est / elle était' + adverbs + masculine past participle (-é / -i) ---
    def _repl_elle_etre_fem(m: re.Match) -> str:
        head = m.group(1)
        w1 = m.group(2)
        coord = m.group(3) or ""
        w2 = m.group(4) or ""
        w1_fem = w1 + "e" if not w1.lower().endswith("e") else w1
        if w2:
            w2_fem = w2 + "e" if not w2.lower().endswith("e") else w2
            return f"{head}{w1_fem}{coord}{w2_fem}"
        return f"{head}{w1_fem}"

    out = re.sub(
        r"\b(elle\s+(?:est|était|sera|serait|soit)\s+(?:(?:pas|plus|jamais|déjà|encore|bien|mal|très|trop|beaucoup|peu|un\s+peu|assez|aussi|vraiment|complètement|entièrement|totalement|plutôt)\s+){0,3})"
        r"(raccourci|reformulé|modifié|condensé|résumé|coupé|tronqué|allongé|détaillé|activé|désactivé|connecté|affiché|masqué|caché|collé|envoyé|chargé|fermé)"
        r"((?:\s+(?:et|ou)\s+(?:(?:beaucoup|vraiment|un\s+peu|bien|très|trop|assez|plutôt|complètement|totalement)\s+){0,3})?"
        r"(raccourci|reformulé|modifié|condensé|résumé|coupé|tronqué|allongé|détaillé|activé|désactivé|connecté|affiché|masqué|caché|collé|envoyé|chargé|fermé))?\b",
        _repl_elle_etre_fem,
        out,
        flags=re.IGNORECASE,
    )

    # --- STEP 7: Preceding COD Agreement ('les différents choix que j'ai faits', 'celles que je t'ai envoyées') ---
    out = re.sub(
        r"\b(les\s+(?:différents\s+|nouveaux\s+|anciens\s+|autres\s+|mêmes\s+|petits\s+|grands\s+|bons\s+|meilleurs\s+)?[a-zà-ÿ]+[sx]|ceux)\s+que\s+"
        r"(j'ai|tu\s+as|il\s+a|on\s+a|nous\s+avons|vous\s+avez|ils\s+ont|j'avais|il\s+avait|j'aurais|tu\s+aurais|il\s+aurait|je\s+t'ai|tu\s+m'as)\s+"
        r"((?:pas\s+(?:encore\s+)?|déjà\s+)?)(fait|mis|pris|dit|écrit|ouvert|offert|découvert|vu|lu|prévu)\b",
        lambda m: f"{m.group(1)} que {m.group(2)} {m.group(3)}{m.group(4) if m.group(4).endswith('s') else m.group(4) + 's'}",
        out,
        flags=re.IGNORECASE,
    )

    def _repl_fem_cod_pp(m: re.Match) -> str:
        stem = m.group(4)
        if stem.lower() not in _FR_ER_VERB_STEMS:
            return m.group(0)
        is_plur = m.group(1).lower().startswith(("les ", "celles", "des ", "certaines", "plusieurs", "quelles"))
        suf = "ées" if is_plur else "ée"
        return f"{m.group(1)} que {m.group(2)} {m.group(3)}{stem}{suf}"

    out = re.sub(
        r"\b(les\s+(?:différentes\s+|nouvelles\s+|anciennes\s+|autres\s+|mêmes\s+|petites\s+|grandes\s+|bonnes\s+|meilleures\s+)?[a-zà-ÿ]+es|celles|la\s+(?:meilleure\s+|nouvelle\s+|dernière\s+|première\s+|seule\s+|même\s+)?[a-zà-ÿ]+e|celle)\s+que\s+"
        r"(j'ai|tu\s+as|il\s+a|on\s+a|nous\s+avons|vous\s+avez|ils\s+ont|j'avais|il\s+avait|j'aurais|tu\s+aurais|il\s+aurait|je\s+t'ai|tu\s+m'as|tu\s+ne\s+m'as|tu\s+ne\s+m'aurais)\s+"
        r"((?:pas\s+(?:encore\s+)?|déjà\s+)?)([A-Za-zÀ-ÿ]{2,})é\b",
        _repl_fem_cod_pp,
        out,
        flags=re.IGNORECASE,
    )

    # --- STEP 8: Direct Object Pronoun 'les' + <verb>és + Preposition ('les filtrés par date' -> 'les filtrer par date') ---
    def _repl_les_inf(m: re.Match) -> str:
        prefix = m.group(1) or ""
        if prefix.strip().lower() in ("tous", "toutes", "parmi", "avec", "sans", "dans", "sur", "pour", "entre", "vers", "chez", "par", "après", "avant"):
            return m.group(0)
        stem = m.group(3)
        if stem.lower() not in _FR_ER_VERB_STEMS:
            return m.group(0)
        return f"{prefix}{m.group(2)}{stem}er {m.group(4)}"

    out = re.sub(
        r"(\b[A-Za-zÀ-ÿ]+\s+)?\b(les\s+)([A-Za-zÀ-ÿ]{2,})és\s+(par|selon|avec|dans|sur|en|pour|sans|comme)\b",
        _repl_les_inf,
        out,
        flags=re.IGNORECASE,
    )

    # --- STEP 9: Singular proper noun + "qu'ils puissent" -> "pour qu'il puisse" / "qu'il puisse" ---
    out = re.sub(
        r"\b(à\s+(?:Antigravity|Claude))\s+(?:pour\s+)?qu'ils\s+puissent\b",
        r"\1 pour qu'il puisse",
        out,
        flags=re.IGNORECASE,
    )
    out = re.sub(
        r"\bsi\s+tu\s+deviens\s+((?:[A-Za-zÀ-ÿ]{2,})er)\b",
        r"si tu devais \1",
        out,
        flags=re.IGNORECASE,
    )
    out = re.sub(
        r"\bdans\s+un\s+quel\s+(Conversation|Chantier|Projet|Fichier|Dossier|Mode|Onglet)\b",
        lambda m: f"dans {'quelle' if m.group(1).lower() == 'conversation' else 'quel'} {m.group(1).lower()}",
        out,
        flags=re.IGNORECASE,
    )

    return out


def _deduplicate_repeated_clauses(text: str) -> str:
    """
    Collapses consecutive repeated 3-to-15 word phrases caused by Whisper looping or speaker restart
    (e.g. "j'ai pas l'impression que je puisse sélectionner mon clavier, j'ai pas l'impression que je puisse sélectionner mon clavier").
    Uses (?<![\\w'’-]) so hyphenated words like "Est-ce que ce que" are never falsely matched.
    """
    if not text:
        return text
    out = text
    for _ in range(2):
        out = re.sub(
            r"(?<![\w'’-])((?:[\w'’-]+\s+){2,14}[\w'’-]+)(?:(?:\s*[,;]\s*|\s+\.\.\.\s*|\s+)+\1(?![\w'’-]))+",
            r"\1",
            out,
            flags=re.IGNORECASE,
        )
    return out


def _clean_html_lists(text: str) -> str:
    """
    Converts HTML <ul><li>...</li></ul> tags into clean Markdown bullet lists ('- ')
    so output is always ready to paste into Antigravity, Discord, Claude, or Markdown editors.
    """
    if "<li" not in text.lower() and "<ul" not in text.lower():
        return text
    out = re.sub(r"</?ul[^>]*>", "\n", text, flags=re.IGNORECASE)
    out = re.sub(r"<li[^>]*>\s*", "\n- ", out, flags=re.IGNORECASE)
    out = re.sub(r"\s*</li>", "", out, flags=re.IGNORECASE)
    out = re.sub(r"\n{3,}", "\n\n", out)
    return out.strip()


def _resolve_spoken_backtracking(text: str) -> str:
    """
    Resolves French & English spoken self-corrections / backtracking ('repentirs') deterministically,
    ONLY when an explicit oral retraction/negation marker is present ('non attends', 'euh non', 'non pardon',
    'enfin non', 'oublie cette dernière phrase', 'scratch that').
    STRICT SAFETY INVARIANT:
      - NEVER triggers on comparative or nuance expressions such as 'plutôt que', 'plutôt', 'ou plutôt',
        'en fait plutôt', 'au lieu de', 'c'est-à-dire', 'je veux dire', 'or rather', bare 'pardon', bare 'non',
        or normal imperatives like 'efface ça' / 'annule ça' / 'oublie ça'.
    """
    if not text:
        return text
    out = text

    # 1. Heal exact Whisper infinitive stutter ("d'avoir fait d'ajouter" -> "d'ajouter")
    out = re.sub(
        r"\b(d'|de\s+)avoir\s+fait\s+(?=(?:d'|de\s+)[a-zàâäéèêëîïôöùûüç]{3,15}(?:er|ir|re)\b)",
        "",
        out,
        flags=re.IGNORECASE,
    )

    # 2. Heal relative clause false-starts ("qui est ce... qui apparaît" -> "qui apparaît")
    out = re.sub(
        r"\b(qui|que)\s+(?:est|fait|a|va|sont)(?:\s+ce)?\s*(?:\.{2,}|…|,)\s*(?=\1\s+[a-zàâäéèêëîïôöùûüç])",
        "",
        out,
        flags=re.IGNORECASE,
    )

    # 3. Heal determiner gender/number self-repair with explicit hesitation pause ("ce... cette loupe" -> "cette loupe")
    out = re.sub(
        r"\b(?:ce|cet|cette|un|une|le|la|mon|ma|ton|ta|son|sa)\s*(?:\.{2,}|…)\s*(?=(?:ce|cet|cette|un|une|le|la|les|des|mon|ma|ton|ta|son|sa)\s+[a-zàâäéèêëîïôöùûüç])",
        "",
        out,
        flags=re.IGNORECASE,
    )

    # 4. Heal doubled subject pronoun after comma at clause start ("Ça, ça doit être" -> "Ça doit être")
    out = re.sub(
        r"(?:^|(?<=[\.\!\?\n]\s))Ça\s*,\s*ça\s+(?=[a-zàâäéèêëîïôöùûüç])",
        "Ça ",
        out,
    )

    # 5. Preposition / Noun head repeated ONLY after an unmistakable oral retraction marker
    #    (NEVER on 'plutôt que', 'plutôt', 'ou plutôt', 'je veux dire', bare 'pardon', or 'que')
    head_pat = (
        r"quand|lorsque|parce\s+que|afin\s+de|il\s+faut|il\s+faudrait|j'aimerais|"
        r"dans|sur|vers|avec|pour|chez|sous|depuis|"
        r"le\s+composant|la\s+fonction|le\s+fichier|le\s+dossier|la\s+branche|le\s+modèle|le\s+port|la\s+version|"
        r"modifier|utiliser|changer|mettre|ajouter|créer"
    )
    corr_marker = (
        r"(?:(?:euh|heu|hum|ah|bah|ben)\s*,?\s*)?"
        r"(?:"
        r"non\s+attends|attends\s+non|enfin\s*,?\s*non|euh\s*,?\s*non|heu\s*,?\s*non|ah\s+non|"
        r"non\s+pardon|euh\s*,?\s*pardon|ah\s+pardon|"
        r"en\s+fait\s*,?\s*non|non\s+en\s+fait|"
        r"(?:non|pardon|euh\s+non|en\s+fait\s+non)\s*,?\s*je\s+(?:voulais|veux)\s+(?:plutôt\s+(?!qu(?:e\b|['’])))?dire|"
        r"en\s+fait\s*,?\s*je\s+voulais\s+plutôt\s+(?!qu(?:e\b|['’]))dire|"
        r"non\s+plutôt(?!\s+qu(?:e\b|['’]))|"
        r"wait\s+no|no\s+wait|actually\s+no|sorry\s+no|sorry\s*,?\s*i\s+meant"
        r")"
        r"(?!\s*,?\s*qu(?:e\b|['’]))"
    )
    out = re.sub(
        rf"(?<!dis\s)(?<!«\s)\b({head_pat})\s+[^\.,;!\?\n]{{1,75}}?(?:\.{{2,}}|…|[,;\.]|\s)+{corr_marker}(?:\s*,?\s*(?:mets[- ]le|fais[- ]le|va|c'est))?(?:\s+plutôt(?!\s+qu(?:e\b|['’])))?\s+(?=\1\b)",
        "",
        out,
        flags=re.IGNORECASE,
    )

    # 6. Technical noun head kept once when target identifier is explicitly retracted ("sur le port 8765 non attends plutôt 18765")
    out = re.sub(
        rf"\b(le\s+port|port|le\s+dossier|dossier|le\s+fichier|fichier|la\s+branche|branche|la\s+version|version|le\s+composant|composant|le\s+modèle|modèle|l['’]onglet|onglet|la\s+page|page|la\s+rubrique|rubrique)\s+([^\s,\.;!\?]+)(?:\.{{2,}}|…|[,;\.]|\s)+{corr_marker}(?:\s+plutôt(?!\s+qu(?:e\b|['’])))?\s*,?\s*(?:(?:le\s+|la\s+|l['’])?(?:port|dossier|fichier|branche|version|composant|modèle|onglet|page|rubrique)\s+)?(?!qu(?:e\b|['’])|ça\b|cela\b)([^\s,\.;!\?]+)",
        r"\1 \3",
        out,
        flags=re.IGNORECASE,
    )

    # 6b. Numeric / hour / unit inline self-repair ONLY on explicit retraction ("14 langues, euh non 15 langues", "à 14h, non pardon 15h30")
    num_unit_pat = (
        r"\d+(?:[,\.:]\d+|[hH]\d{0,2})?"
        r"(?:\s*(?:%|px|ms|s|h|mo|go|ko|mb|gb|hz|khz|€|\$|euros?|dollars?|langues?|fois|minutes?|secondes?|heures?|jours?|semaines?|mois|ans?|colonnes?|lignes?|mots?|fichiers?|modèles?))?"
    )
    out = re.sub(
        rf"(?<!\d)(?:(à|de|vers|sur|pour|en)\s+)?({num_unit_pat})\s*(?:\.{{2,}}|…|[,;\.]|\s)+{corr_marker}(?:\s+plutôt(?!\s+qu(?:e\b|['’])))?(?:\s*,?\s*(?:à|de|vers|sur|pour|en))?\s*,?\s*({num_unit_pat})(?!\w)",
        lambda m: f"{m.group(1) + ' ' if m.group(1) else ''}{m.group(3)}",
        out,
        flags=re.IGNORECASE,
    )

    # 7. Short 1-to-3 word complement / day / month / position replaced ONLY after explicit retraction marker
    short_comp_pat = (
        r"à\s+gauche|à\s+droite|en\s+haut(?:\s+à\s+(?:droite|gauche))?|en\s+bas(?:\s+à\s+(?:droite|gauche))?|"
        r"au\s+début|à\s+la\s+fin|avant|après|oui|non|"
        r"en\s+bleu|en\s+rouge|en\s+vert|en\s+violet|en\s+noir|en\s+blanc|"
        r"lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|"
        r"demain|après-demain|aujourd['’]hui|hier|ce\s+matin|ce\s+soir|cet\s+après-midi|"
        r"janvier|février|mars|avril|mai|juin|juillet|août|septembre|octobre|novembre|décembre|"
        r"monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|today|yesterday"
    )
    out = re.sub(
        rf"(?<!je\sdis\s)(?<!on\sdit\s)(?<!«\s)\b({short_comp_pat})\s*(?:[,;\.]|\s)\s*{corr_marker}(?:\s+plutôt(?!\s+qu(?:e\b|['’])))?\s*,?\s*(?!qu(?:e\b|['’])|ça\b|cela\b)({short_comp_pat})\b",
        r"\2",
        out,
        flags=re.IGNORECASE,
    )

    # 7b. Cross-punctuation / mid-monologue clause self-repair ONLY on explicit retraction:
    #     e.g. "On va le mettre en haut à droite. Euh non pardon, mets-le plutôt dans les paramètres."
    def _replace_retracted_clause(m: re.Match) -> str:
        lead = m.group(1) or ""
        old_clause = m.group(2) or ""
        new_starter = m.group(3) or ""
        if any(q in old_clause for q in ("«", "»", '"')):
            return m.group(0)
        cleaned_starter = re.sub(r"\s+plutôt\b(?!\s+qu(?:e\b|['’]))", "", new_starter, count=1, flags=re.IGNORECASE)
        if (not lead or re.search(r"[\.\!\?\n]\s*$", lead)) and cleaned_starter:
            cleaned_starter = cleaned_starter[0].upper() + cleaned_starter[1:]
        return f"{lead}{cleaned_starter}"

    retract_bridge = (
        r"(?:(?:euh|heu|hum|ah|bah|ben)\s*,?\s*)?"
        r"(?:non\s+pardon|euh\s+non|non\s+attends|attends\s+non|en\s+fait\s+non|enfin\s+non|"
        r"non\s*,?\s*je\s+reformule|pardon\s*,?\s*je\s+reformule|non\s*,?\s*je\s+recommence|"
        r"(?:non|pardon|euh\s+non)\s*,?\s*je\s+(?:voulais|veux)\s+(?:plutôt\s+(?!qu(?:e\b|['’])))?dire|"
        r"en\s+fait\s*,?\s*je\s+voulais\s+plutôt\s+(?!qu(?:e\b|['’]))dire|"
        r"wait\s+no|no\s+wait|actually\s+no|sorry\s*,?\s*i\s+meant)"
        r"(?:\s*,?\s*plutôt(?!\s+qu(?:e\b|['’])))?\s*[,:\s]+"
    )
    new_clause_head = (
        r"(?:(?:mets|mettons|place|plaçons|ajoute|ajoutons|déplace|déplaçons|garde|gardons|laisse|laissons|"
        r"utilise|utilisons|fais|faisons|affiche|affichons|crée|créons|passe|passons|change|changeons)[- ]?(?:le|la|les|ça|cela)?(?:\s+plutôt(?!\s+qu(?:e\b|['’])))?|"
        r"(?:on\s+va|je\s+vais|il\s+faut|il\s+faudrait|j'aimerais|je\s+préfère|tu\s+peux|peux-tu|c'est\s+mieux)(?:\s+plutôt(?!\s+qu(?:e\b|['’])))?|"
        r"(?:qu'on|que\s+je|qu'il|qu'elle)|"
        r"(?:put|move|keep|use|make|add|let's|we\s+should|i\s+want\s+to))\b"
    )
    out = re.sub(
        rf"(^|[\.\!\?\n]\s+)((?![^\.\!\?\n]*\b(?:je\s+dis|on\s+dit|par\s+exemple)\b)[^\.\!\?\n]{{5,120}}?)(?:\.{{2,}}|…|[,;\.\!\?])\s*{retract_bridge}({new_clause_head})",
        _replace_retracted_clause,
        out,
        flags=re.IGNORECASE,
    )

    # 8. Explicit meta-utterance cancellation ONLY when referring to the spoken sentence itself
    #    (NEVER on normal imperatives like 'efface ça', 'annule ça', 'oublie ça', or 'delete that')
    cancel_phrase_re = (
        r"(?:scratch\s+that(?:\s+last\s+(?:part|sentence|clause))?|"
        r"delete\s+(?:that\s+last|the\s+last)\s+(?:part|sentence|clause)|"
        r"forget\s+what\s+i\s+just\s+said|"
        r"oublie\s+(?:cette\s+(?:dernière\s+)?phrase|la\s+(?:dernière\s+)?phrase|ce\s+que\s+je\s+viens\s+de\s+dire)|"
        r"efface\s+(?:cette\s+(?:dernière\s+)?phrase|la\s+phrase\s+d['’]avant|la\s+dernière\s+phrase|ce\s+que\s+je\s+viens\s+de\s+dire)|"
        r"annule\s+(?:cette\s+(?:dernière\s+)?phrase|la\s+dernière\s+phrase|ce\s+que\s+je\s+viens\s+de\s+dire)|"
        r"laisse\s+tomber\s+ce\s+que\s+je\s+viens\s+de\s+dire)"
    )
    out = re.sub(
        rf"(?:^|(?<=[\.\!\?\n]\s))(?![^\.\!\?\n]*[«\"])[^\.\!\?\n]{{2,135}}?(?:\.{{2,}}|…|[,;\.\!\?]|\s)\s*(?:(?:euh|heu|ah|non)\s*,?\s*)?{cancel_phrase_re}[,\.\!\?\s]*",
        "",
        out,
        flags=re.IGNORECASE,
    )
    out = re.sub(r"\bplutôt\s+plutôt\b", "plutôt", out, flags=re.IGNORECASE)
    return out.strip()


def _compact_redundant_restatements(text: str) -> str:
    """
    Preserves the speaker's deliberate clause structure, anaphora ('parce que..., parce que...'),
    and spatial/temporal qualifiers without unrequested inline rewriting.
    Verbatim consecutive stutters are already handled by `_deduplicate_repeated_clauses`.
    """
    return text


def _apply_spoken_formatting_commands(
    text: str,
    voice_commands_config: Optional[Dict[str, bool]] = None,
) -> str:
    """
    Implements spoken formatting, line breaks, inline parentheses, and smart dash bullet lists,
    respecting individual per-command ON/OFF toggles in `voice_commands_config`.
    """
    if not text:
        return text
    cfg = voice_commands_config or {}
    out = text

    def _enabled(cmd_id: str) -> bool:
        return bool(cfg.get(cmd_id, True))

    # Guard against prose descriptions of punctuation/formatting ("un point d'interrogation", "deux points importants",
    # "à la ligne 42", "passer à la ligne", "mettre ça entre parenthèses", etc.)
    prose_det_guard = r"(?<!\bun\s)(?<!\bune\s)(?<!\ble\s)(?<!\bla\s)(?<!\bles\s)(?<!\bdes\s)(?<!\bdu\s)(?<!\bde\s)(?<!\bce\s)(?<!\bcet\s)(?<!\bcette\s)(?<!\bces\s)(?<!\bsans\s)(?<!\bavec\s)(?<!\baucun\s)"
    prose_wrap_verb_guard = (
        r"(?<!\bcomme\s)(?<!\bexemple\s)(?<!\bdire\s)(?<!\bdit\s)(?<!\bdis\s)"
        r"(?<!\bmettre\s)(?<!\bmets\s)(?<!\bmet\s)(?<!\bmis\s)(?<!\bajouter\s)(?<!\bajoute\s)"
        r"(?<!\bécrire\s)(?<!\bécris\s)(?<!\bécrit\s)(?<!\bafficher\s)(?<!\baffiche\s)(?<!\blaisser\s)(?<!\blaisse\s)(?<!\bgarder\s)(?<!\bgarde\s)"
        r"(?<!\bça\s)(?<!\bcela\s)"
    )

    # 1. Line breaks & paragraphs (strictly guarded against 'à la ligne 42', 'passer à la ligne', 'un retour à la ligne', 'a line break')
    if _enabled("cmd_new_paragraph"):
        out = re.sub(
            rf"[,\.\s]*{prose_det_guard}\b(?:start\s+a\s+new\s+paragraph|saute\s+une\s+ligne|(?:^|(?<=[\.,!\?\n]\s))(?:new\s+paragraph|nouveau\s+paragraphe))\b(?!\s+(?:de\b|d['’]|dans\b|pour\b|sur\b|qui\b|que\b))[,\.\s]*",
            "\n\n",
            out,
            flags=re.IGNORECASE,
        )
    if _enabled("cmd_newline"):
        out = re.sub(
            rf"[,\.\s]*{prose_det_guard}(?<!\bpasser\s)(?<!\bpasse\s)(?<!\baller\s)(?<!\bva\s)(?<!\brevenir\s)(?<!\brevient\s)\b(?:retour\s+à\s+la\s+ligne)(?!\s+(?:\d+|automatique|auto|forcé|suivante|précédente|dans\b|sur\b|pour\b|du\b|de\b|d['’]))[,\.\s]*",
            "\n",
            out,
            flags=re.IGNORECASE,
        )

    # 2. Em-dash & explicit punctuation commands (strictly guarded against 'deux points importants', 'un point d'interrogation', etc.)
    if _enabled("cmd_dash_em"):
        out = re.sub(rf"\s*{prose_det_guard}\b(?:em\s+dash|tiret\s+cadratin)\b\s*", " — ", out, flags=re.IGNORECASE)
    if _enabled("cmd_colon"):
        out = re.sub(
            rf"(?<!\ba\s)(?<!\bvoici\s)(?<!\bvoilà\s)(?<!\bentre\s)(?<!\bsur\s)(?<!\bdans\s)(?<!\bpour\s)(?<!\ben\s){prose_det_guard}\s+\bdeux[- ]points\b(?!\s+(?:importants?|essentiels?|principaux|suivants?|différents?|distincts?|clés?|majeurs?|mineurs?|précis|spécifiques?|de\b|d['’]|à\b|qui\b|que\b|qu['’]|où\b|dont\b))\s*",
            " : ",
            out,
            flags=re.IGNORECASE,
        )
    if _enabled("cmd_semicolon"):
        out = re.sub(rf"{prose_det_guard}\s+\bpoint[- ]virgule\b\s*", " ; ", out, flags=re.IGNORECASE)
    if _enabled("cmd_question_mark"):
        out = re.sub(rf"{prose_det_guard}\s+\bpoint\s+d['’]interrogation\b(?!\s+(?:à\b|en\b|dans\b|sur\b|après\b|avant\b))", " ?", out, flags=re.IGNORECASE)
    if _enabled("cmd_exclamation_mark"):
        out = re.sub(rf"{prose_det_guard}\s+\bpoint\s+d['’]exclamation\b(?!\s+(?:à\b|en\b|dans\b|sur\b|après\b|avant\b))", " !", out, flags=re.IGNORECASE)
    if _enabled("cmd_ellipsis"):
        out = re.sub(rf"{prose_det_guard}\s+\bpoints\s+de\s+suspension\b(?!\s+(?:à\b|en\b|dans\b|sur\b|après\b|avant\b|par\b))", "…", out, flags=re.IGNORECASE)

    # 3. Parentheses, quotes, backticks, brackets
    if _enabled("cmd_parentheses"):
        out = re.sub(
            r"\b(?:open\s+parenthes[ie]s|ouvre\s+(?:la\s+parenthèse|les\s+parenthèses))\b\s*",
            "(",
            out,
            flags=re.IGNORECASE,
        )
        out = re.sub(
            r"\s*\b(?:close\s+parenthes[ie]s|ferme\s+(?:la\s+parenthèse|les\s+parenthèses)|fin\s+de\s+parenthèses?)\b",
            ")",
            out,
            flags=re.IGNORECASE,
        )
        out = re.sub(
            rf"{prose_wrap_verb_guard},?\s*\bentre\s+parenthèses\b\s*,?\s*([^\.,;\!\?\n\(\)]{{1,65}}?)\s*(?:\)|(?=[,\.;\!\?\n]|$))",
            lambda m: (
                m.group(0)
                if re.match(r"^(?:ou\s+des|et\s+des|ça\s+doit|tu\s+peux|pour\s+que|afin\s+de|si\s+|quand\s+)\b", m.group(1).strip(), flags=re.IGNORECASE)
                else f" ({m.group(1).strip()})"
            ),
            out,
            flags=re.IGNORECASE,
        )
        out = re.sub(r"\)\s*,\s+", ") ", out)

    if _enabled("cmd_quotes"):
        out = re.sub(r"\b(?:open\s+quotes?|ouvre\s+les\s+guillemets)\b\s*", "« ", out, flags=re.IGNORECASE)
        out = re.sub(r"\s*\b(?:close\s+quotes?|ferme\s+les\s+guillemets|fin\s+de\s+guillemets)\b", " »", out, flags=re.IGNORECASE)
        out = re.sub(
            rf"{prose_wrap_verb_guard},?\s*\bentre\s+guillemets\b\s*,?\s*([A-Za-zÀ-ÿ0-9'_-]+(?:\s+[A-Za-zÀ-ÿ0-9'_-]+){{0,5}})(?=[,\.;\!\?\s]|$)",
            r" « \1 »",
            out,
            flags=re.IGNORECASE,
        )

    if _enabled("cmd_backticks"):
        out = re.sub(
            rf"{prose_wrap_verb_guard},?\s*\b(?:entre\s+backticks?|code\s+inline)\b\s*,?\s*([A-Za-zÀ-ÿ0-9_./-]+(?:\s+[A-Za-zÀ-ÿ0-9_./-]+){{0,3}})(?=[,\.;\!\?\s]|$)",
            r" `\1`",
            out,
            flags=re.IGNORECASE,
        )

    if _enabled("cmd_brackets"):
        out = re.sub(
            rf"{prose_wrap_verb_guard},?\s*\bentre\s+crochets\b\s*,?\s*([A-Za-zÀ-ÿ0-9_./-]+(?:\s+[A-Za-zÀ-ÿ0-9_./-]+){{0,4}})(?=[,\.;\!\?\s]|$)",
            r" [\1]",
            out,
            flags=re.IGNORECASE,
        )

    # 5. Explicit spoken bullet items: "tiret X, tiret Y" -> "\n- X\n- Y"
    if _enabled("cmd_bullet_list"):
        if len(re.findall(r"(?:^|[\.,;:\n]\s*)\btiret\s+[A-Za-zÀ-ÿ0-9]", out, flags=re.IGNORECASE)) >= 2:
            out = re.sub(
                r"(?:^|[\.,;:\n]\s*)\btiret\s+([A-Za-zÀ-ÿ0-9])",
                lambda m: f"\n- {m.group(1).upper()}",
                out,
                flags=re.IGNORECASE,
            )

    # 6-8. Auto dash-list (- ) when dictating enumerations
    if _enabled("cmd_auto_enumeration_bullets"):
        if re.search(r"\bpremièrement\b", out, flags=re.IGNORECASE) and re.search(
            r"\bdeuxièmement\b", out, flags=re.IGNORECASE
        ):
            ordinals_fr = [
                (r"(?:^|[\.,;:\n]\s*|\s+)\b(premièrement)\b\s*,?\s*", "\n- Premièrement, "),
                (r"(?:[\.,;:\n]\s*|\s+)\b(deuxièmement)\b\s*,?\s*", "\n- Deuxièmement, "),
                (r"(?:[\.,;:\n]\s*|\s+)\b(troisièmement)\b\s*,?\s*", "\n- Troisièmement, "),
                (r"(?:[\.,;:\n]\s*|\s+)\b(quatrièmement)\b\s*,?\s*", "\n- Quatrièmement, "),
                (r"(?:[\.,;:\n]\s*|\s+)\b(cinquièmement)\b\s*,?\s*", "\n- Cinquièmement, "),
            ]
            for pat, rep in ordinals_fr:
                out = re.sub(pat, rep, out, flags=re.IGNORECASE)
            out = out.strip()

        if re.search(r"\bpremier\s+point\b", out, flags=re.IGNORECASE) and re.search(
            r"\b(?:deuxième|second)\s+point\b", out, flags=re.IGNORECASE
        ):
            pts_fr = [
                (r"(?:^|[\.,;:\n]\s*)\bpremier\s+point\b\s*[,:]?\s*", "\n- "),
                (r"(?:[\.,;:\n]\s*|\s+)\b(?:deuxième|second)\s+point\b\s*[,:]?\s*", "\n- "),
                (r"(?:[\.,;:\n]\s*|\s+)\btroisième\s+point\b\s*[,:]?\s*", "\n- "),
                (r"(?:[\.,;:\n]\s*|\s+)\bquatrième\s+point\b\s*[,:]?\s*", "\n- "),
            ]
            for pat, rep in pts_fr:
                out = re.sub(pat, rep, out, flags=re.IGNORECASE)
            out = out.strip()

        if (
            re.search(r"\bd'abord\b", out, flags=re.IGNORECASE)
            and re.search(r"\bensuite\b", out, flags=re.IGNORECASE)
            and re.search(r"\benfin\b", out, flags=re.IGNORECASE)
            and "\n- " not in out
        ):
            out = re.sub(r"(?:[\.,;:]\s*)\bd'abord\b\s*,?\s*", "\n- D'abord, ", out, count=1, flags=re.IGNORECASE)
            out = re.sub(r"(?:[\.,;]\s*|\s+et\s+)\bensuite\b\s*,?\s*", "\n- Ensuite, ", out, flags=re.IGNORECASE)
            out = re.sub(r"(?:[\.,;]\s*|\s+et\s+)\benfin\b\s*,?\s*", "\n- Enfin, ", out, count=1, flags=re.IGNORECASE)
            out = out.strip()

    # 9. Explicit request for bullet / dash list ("en liste à puces : X, Y, Z" or "sous forme de tirets : X, Y, Z")
    def _format_explicit_list_block(m: re.Match) -> str:
        intro = m.group(1).strip()
        tail = m.group(2).strip().rstrip(".")
        items = [it.strip() for it in re.split(r",\s*(?:et\s+)?|\s+et\s+", tail) if it.strip()]
        if len(items) >= 2:
            formatted = "\n".join(f"- {it[0].upper() + it[1:]}" for it in items)
            return f"{intro} :\n{formatted}" if intro else formatted
        return m.group(0)

    if _enabled("cmd_bullet_list"):
        out = re.sub(
            r"([^\.\!\?\n]{0,80}?)\s*(?:,\s*)?\b(?:en\s+liste\s+à\s+puces|sous\s+forme\s+de\s+tirets|en\s+tirets)\s*[,:]\s*([^\.\!\?\n]{10,260})",
            _format_explicit_list_block,
            out,
            flags=re.IGNORECASE,
        )

    return out


def _breathe_long_runon_sentences(text: str) -> str:
    """
    When a spoken sentence exceeds 36 words and chains multiple independent clauses with commas
    (', mais par contre ', ', comme ça je ', ', et pour cela ', ', mais c'est pour ça que '),
    splits them into clean, readable sentences.
    """
    if len(text.split()) < 36:
        return text

    out = text
    clause_splits = [
        (r",\s+mais\s+par\s+contre\b\s*,?", ". Mais par contre,"),
        (r",\s+comme\s+ça\s+(?=(?:je|tu|on|il|elle|nous|vous|ça)\b)", ". Comme ça, "),
        (r",\s+et\s+pour\s+cela\b\s*,?", ". Et pour cela,"),
        (r",\s+mais\s+c'est\s+pour\s+ça\s+que\b", ". Mais c'est pour ça que"),
        (r",\s+mais\s+je\s+laisse\b", ". Mais je laisse"),
    ]
    for pat, rep in clause_splits:
        out = re.sub(pat, rep, out, flags=re.IGNORECASE)
    return out


def _structure_paragraphs(text: str) -> str:
    """
    Splits long single-block dictations (> 65 words, >= 4 sentences) into clean, readable paragraphs
    at discourse markers ('Ensuite,', 'Par ailleurs,', 'Autre chose,', 'Concernant', etc.),
    matching the multi-paragraph layout.
    """
    if "\n" in text or len(text.split()) < 65:
        return text
    out = re.sub(
        r"([\.!\?])\s+(?=(?:Ensuite\b|Par ailleurs\b|De plus\b|Autre chose\b|Maintenant\b|Concernant\b|Du côté de\b|Au niveau de\b|Deuxièmement\b|Troisièmement\b|Enfin\b|En résumé\b))",
        r"\1\n\n",
        text,
    )
    return out


QUESTION_STARTERS_RE = re.compile(
    r"^(?:est-ce\s+qu|qu'est-ce\s+qu|comment\b|pourquoi\b|quand\s+est-ce|où\s+est|où\s+sont|where\s+en\s+sommes|où\s+en\s+sommes|quel(?:le)?s?\s+(?:est|sont)\b|combien\b|peux-tu\b|pourrais-tu\b|veux-tu\b|as-tu\b|avez-vous\b|penses-tu\b|crois-tu\b|faut-il\b|y\s+a-t-il\b|tu\s+peux\s+me\s+(?:dire|guider|montrer|expliquer)\b|tu\s+sais\s+(?:si|comment|où|pourquoi)\b|can\s+you\b|could\s+you\b|would\s+you\b|do\s+you\b|did\s+you\b|are\s+you\b|is\s+it\b|is\s+there\b|what\s+(?:is|are|do|does|did|should)\b|how\s+(?:do|does|can|to|is|are)\b|why\s+(?:is|are|do|did)\b)",
    flags=re.IGNORECASE,
)

QUESTION_INLINE_RE = re.compile(
    r"(?:\best-ce\s+qu|\bqu'est-ce\s+qu|\bpeux-tu\b|\bpourrais-tu\b|\bpenses-tu\b|\bvois-tu\b|\bcrois-tu\b|\bsais-tu\b|\bveux-tu\b|\bt'en\s+penses\s+quoi\b|\bqu'en\s+penses-tu\b|\bc'est\s+quoi\s+la\s+suite\b|\bcomment\s+ça\s+se\s+passe\b|\bcomment\s+on\s+fait\b|\bqu'est-ce\s+que\s+tu\s+en\s+penses\b)",
    flags=re.IGNORECASE,
)

# Note: `,\s*non` requires a preceding comma so negative statements like "Eh bien non." are NEVER turned into questions!
QUESTION_ENDINGS_RE = re.compile(
    r"(?:\bou\s+pas|\bou\s+pas\s+encore|\bou\s+quoi|\bn'est-ce\s+pas|,\s*tu\s+vois|,\s*tu\s+penses|,\s*tu\s+crois|,\s*non|,\s*right|\bisn't\s+it|\bdon't\s+you|\bor\s+not)\s*[\.\!\?]*$",
    flags=re.IGNORECASE,
)

NON_QUESTION_NEGATIVE_RE = re.compile(
    r"^(?:eh\s+bien\s+non|et\s+bien\s+non|mais\s+non|bah\s+non|ben\s+non|ah\s+non|bien\s+sûr\s+que\s+non|absolument\s+pas|pas\s+du\s+tout|non\s+merci|rien\s+à\s+faire)\b",
    flags=re.IGNORECASE,
)

# Declarative openings or indirect questions ("pour voir si...", "j'aimerais savoir si...") that must NEVER be turned into '?' by prosody
DECLARATIVE_NON_QUESTION_RE = re.compile(
    r"^(?:c'est\s+un\b|c'est\s+une\b|c'est\s+pour\b|ce\s+n'est\b|j'aimerais\b|je\s+voudrais\b|je\s+veux\b|je\s+pense\b|je\s+trouve\b|je\s+vois\b|je\s+remarque\b|je\s+ne\b|j'ai\b|il\s+faut\b|il\s+faudrait\b|il\s+y\s+a\b|autre\b|et\s+attention\b|attention\b|par\s+contre\b|en\s+revanche\b|parce\s+qu|car\b|voilà\b)",
    flags=re.IGNORECASE,
)

INDIRECT_QUESTION_RE = re.compile(
    r"\b(?:pour\s+voir\s+si|savoir\s+si|je\s+me\s+demande\s+si|je\s+ne\s+sais\s+pas\s+si|vérifier\s+si|regarder\s+si|tester\s+si|voir\s+s'il|voir\s+si\s+on|voir\s+si\s+je|voir\s+si\s+ça)\b",
    flags=re.IGNORECASE,
)

EXCLAMATION_SHORT_RE = re.compile(
    r"^(?:ok\s+super|super|génial|parfait|nickel|trop\s+bien|excellent|bravo|incroyable|magnifique|let's\s+go|awesome|great|perfect|amazing)\s*[\.\?]*$",
    flags=re.IGNORECASE,
)


def _apply_question_and_intonation_punctuation(text: str, prosody_intonation: str = "neutral") -> str:
    """
    Ensures interrogative sentences (syntactic questions in FR/EN or short rising-pitch questions)
    end with '?' (or ' ?'), and emphatic exclamations end with '!'.
    Never converts ellipses ('...'), negative statements ('Eh bien non.'), or declarative/indirect
    statements ('C'est un indicateur... pour voir si...') into '?'.
    """
    if not text or not text.strip():
        return text

    # Normalize accidental "...?" from LLM into "..."
    cleaned_input = re.sub(r"(\.{2,}|…)\s*\?", r"\1", text.strip())

    # If a direct question ("Est-ce que...", "Peux-tu...", "Pourrais-tu...") is followed by an explanatory clause
    # (", car ...", " car ...", ", parce que ..."), close the question with " ?" before "Car / Parce que"
    cleaned_input = re.sub(
        r"(\b(?:Est-ce\s+qu|Peux-tu\b|Pourrais-tu\b)[^\?\!\.\n]{20,145}?),?\s+\b(car|parce\s+qu[e'])\b",
        lambda m: f"{m.group(1).strip()} ? {m.group(2)[0].upper() + m.group(2)[1:]}",
        cleaned_input,
        flags=re.IGNORECASE,
    )

    parts = re.split(r"(\.{2,}|…|[\.!\?]+(?:\s+|$))", cleaned_input)
    rebuilt: List[str] = []

    i = 0
    num_parts = len(parts)
    while i < num_parts:
        sent = parts[i]
        delim = parts[i + 1] if (i + 1) < num_parts else ""
        is_last_sentence = not any(p.strip() for p in parts[i + 2 :])
        clean_s = sent.strip()

        if clean_s:
            is_ellipsis = (".." in delim) or ("…" in delim) or clean_s.endswith(("..", "…"))
            is_negative_statement = bool(NON_QUESTION_NEGATIVE_RE.search(clean_s))
            is_declarative = bool(DECLARATIVE_NON_QUESTION_RE.search(clean_s))
            has_indirect_si = bool(INDIRECT_QUESTION_RE.search(clean_s))
            has_explicit_q_syntax = bool(
                QUESTION_STARTERS_RE.search(clean_s)
                or QUESTION_INLINE_RE.search(clean_s)
                or QUESTION_ENDINGS_RE.search(clean_s)
            )

            # If a sentence is an indirect question ("J'aimerais savoir... pour voir si ça bouge") without explicit question syntax,
            # ensure it ends with a period '.' and NEVER a '?'
            if (is_negative_statement or (has_indirect_si and not has_explicit_q_syntax)) and "?" in delim:
                trail_space = " " if delim.endswith(" ") else ("\n" if delim.endswith("\n") else "")
                delim = f".{trail_space}"
            elif not is_ellipsis and not is_negative_statement:
                is_q = has_explicit_q_syntax
                # Only allow acoustic rising intonation to add '?' on short (2-7 word) non-declarative clauses
                if (
                    not is_q
                    and not is_declarative
                    and not has_indirect_si
                    and is_last_sentence
                    and prosody_intonation == "rising_question"
                ):
                    word_cnt = len(clean_s.split())
                    if 2 <= word_cnt <= 7:
                        is_q = True

                is_excl = bool(EXCLAMATION_SHORT_RE.search(clean_s)) or (
                    is_last_sentence and prosody_intonation == "exclamation" and len(clean_s.split()) <= 8 and not is_q
                )

                if is_q and "?" not in delim:
                    trail_space = " " if delim.endswith(" ") else ("\n" if delim.endswith("\n") else "")
                    delim = f" ?{trail_space}"
                elif is_excl and "!" not in delim and "?" not in delim:
                    trail_space = " " if delim.endswith(" ") else ("\n" if delim.endswith("\n") else "")
                    delim = f" !{trail_space}"

        rebuilt.append(sent + delim)
        i += 2

    out = "".join(rebuilt).strip()
    # Normalize French typographic spacing before '?' and '!' at sentence boundaries
    out = re.sub(r"(?<=[A-Za-zÀ-ÿ0-9\"'»\)])\s*([?!]+)(?=\s|$)", r" \1", out)
    return out


def _format_spoken_shortcuts(text: str) -> str:
    """
    Converts spoken keyboard shortcuts like 'contrôle shift n' -> 'Ctrl+Shift+N',
    'contrôle c' -> 'Ctrl+C', 'alt tab' -> 'Alt+Tab'.
    """
    def _repl_three(m: re.Match) -> str:
        k1, k2, k3 = m.group(1).lower(), m.group(2).lower(), m.group(3).upper()
        m1 = "Ctrl" if "contr" in k1 or k1 == "ctrl" else ("Alt" if k1 == "alt" else "Shift")
        m2 = "Shift" if k2 in ("shift", "maj") else ("Alt" if k2 == "alt" else "Ctrl")
        return f"{m1}+{m2}+{k3}"

    def _repl_two(m: re.Match) -> str:
        k1, k2 = m.group(1).lower(), m.group(2).upper()
        m1 = "Ctrl" if "contr" in k1 or k1 == "ctrl" else ("Alt" if k1 == "alt" else "Shift")
        if k2.lower() == "tab":
            k2 = "Tab"
        elif k2.lower() in ("suppr", "delete"):
            k2 = "Suppr"
        elif k2.lower() in ("espace", "space"):
            k2 = "Space"
        return f"{m1}+{k2}"

    out = re.sub(
        r"(?<!\ble\s)(?<!\bun\s)(?<!\bce\s)(?<!\bdu\s)(?<!\bau\s)(?<!\bil\s)(?<!\belle\s)(?<!\bon\s)(?<!\bje\s)(?<!\btu\s)\b(contrôle|controle|ctrl|alt|shift)\s+(shift|maj|alt|contrôle|controle|ctrl)\s+([a-zA-Z0-9])\b",
        _repl_three,
        text,
        flags=re.IGNORECASE,
    )
    out = re.sub(
        r"(?<!\ble\s)(?<!\bun\s)(?<!\bce\s)(?<!\bdu\s)(?<!\bau\s)(?<!\bmon\s)(?<!\bton\s)(?<!\bson\s)(?<!\baucun\s)(?<!\bchaque\s)(?<!\bil\s)(?<!\belle\s)(?<!\bon\s)(?<!\bje\s)(?<!\btu\s)(?<!\bqui\s)\b(contrôle|controle|ctrl|alt)\s+(?!a\s+[a-zàâäéèêëîïôöùûüç]{2,}|y\s+compris\b|\d\s+(?:fois|par|sur|%)\b)([a-zA-Z0-9]|tab|suppr|espace)\b",
        _repl_two,
        out,
        flags=re.IGNORECASE,
    )
    return out


WHISPER_SUBTITLE_HALLUCINATIONS_RE = re.compile(
    r"(?:"
    r"\bClosed\s+Caption(?:ing|s|ed)?(?:\s*,?\s*(?:Closed\s+Caption(?:ing|s|ed)?|Inc\.?|Ltd\.?|Corp\.?|by\s+[^\.\!\?\n]+))*[\.,!\?\s]*|"
    r"\b(?:Subtitles?|Captions?|Captioned|Transcribed)\s+(?:by|par)\s+[^\.\!\?\n]{2,50}[\.,!\?\s]*|"
    r"\bSous-titr(?:es?|age)s?\s+(?:réalisés?|de|par|fait\s+par|Société|Canada|Radio-Canada|Société\s+Radio-Canada|France\s+Télévisions|TV5\s*Monde|ARTE|M6|TF1|ST['’]?\s*\d+|Vision\s+Globale|CNST|france\.tv|français|FR)(?:\s+(?:par\s+)?(?:la\s+)?(?:communauté\s+d['’]Amara\.org|Radio-Canada|Société\s+Radio-Canada|Canada|France\s+Télévisions|TV5\s*Monde|ARTE|M6|TF1|les\s+téléspectateurs))?[\.,!\?\s]*|"
    r"(?:^|(?<=[\.\!\?]\s))(?:Société\s+)?Radio-Canada\s*[\.,!\?]*\s*|"
    r"(?:^|(?<=[\.\!\?]\s))Sous-titr(?:es?|age)s?\s*[\.,!\?]+\s*|"
    r"\bMerci\s+d['’]avoir\s+regardé(?:\s+cette\s+vidéo)?[\.,!\?\s]*|"
    r"\bThank(?:s|\s+you)\s+for\s+watching(?:\s+this\s+video)?[\.,!\?\s]*|"
    r"\bN['’]oubliez\s+pas\s+de\s+vous\s+abonner[\.,!\?\s]*|"
    r"\bPlease\s+subscribe(?:\s+and\s+like)?[\.,!\?\s]*|"
    r"\bAmara\.org[\.,!\?\s]*"
    r")",
    flags=re.IGNORECASE,
)


def _strip_whisper_hallucinations_and_loops(text: str) -> str:
    """
    Eliminates Whisper CTranslate2 autoregressive repetition loops and silence/subtitle hallucinations:
      - Subtitle / broadcast credits ('Closed Caption Inc', 'Sous-titres Canada', 'Sous-titres de Radio-Canada', 'Amara.org', etc.)
      - Single-word or 2-word silence loops repeated >= 3 times (e.g. 'Closed Captioning, Closed Captioning, Closed Captioning')
      - Multi-word sentence or clause loops repeated >= 3 times
    """
    if not text or not text.strip():
        return text

    out = WHISPER_SUBTITLE_HALLUCINATIONS_RE.sub(" ", text)

    # 1. Remove standalone 1-to-2 word sentence/comma loops repeated >= 3 times:
    def _clean_short_token_loops(m: re.Match) -> str:
        full_match = m.group(0)
        token = m.group(1).strip()
        reps = len(re.findall(rf"\b{re.escape(token)}\b", full_match, flags=re.IGNORECASE))
        trailing = m.group(2) or ""
        if reps >= 3:
            return " "
        return f"{token}{trailing} "

    out = re.sub(
        r"\b([A-Za-zÀ-ÿ0-9_-]{2,}(?:\s+[A-Za-zÀ-ÿ0-9_-]{2,})?)\s*[\.,!\?]+\s*(?:\1\s*[\.,!\?]+\s*){2,}(?:\1\b(\s*[\.,!\?]*))?",
        _clean_short_token_loops,
        out,
        flags=re.IGNORECASE,
    )

    # 2. Collapse inline unpunctuated 1-to-4 word loops repeated >= 3 times ("Closed Captioning, Closed Captioning, Closed Captioning" -> "")
    def _collapse_inline_word_loops(m: re.Match) -> str:
        full_m = m.group(0)
        phrase = m.group(1).strip()
        reps = len(re.findall(rf"\b{re.escape(phrase)}\b", full_m, flags=re.IGNORECASE))
        if reps >= 3 and len(phrase.split()) <= 2:
            return ""
        return phrase

    out = re.sub(
        r"\b([A-Za-zÀ-ÿ0-9_-]{2,}(?:\s+[A-Za-zÀ-ÿ0-9_-]{2,}){0,3})(?:[\s,;:]+\1){2,}\b",
        _collapse_inline_word_loops,
        out,
        flags=re.IGNORECASE,
    )

    # 3. Sentence-level fuzzy loop detector for 3-to-12 word sentences repeated >= 3 times
    #    (handles slight Whisper variations like "Je ne sais pas si tu te n'as." + "Je sais pas si tu te n'as." x14)
    def _norm_loop_sig(s: str) -> str:
        words = re.findall(r"[a-zàâäéèêëîïôöùûüç0-9]+", s.lower())
        # Filter tiny optional negation/pronoun particles that Whisper randomly drops between loop iterations
        core = [w for w in words if w not in ("ne", "n", "pas", "te", "t", "le", "la", "les", "de", "du", "des", "un", "une", "en", "y")]
        return " ".join(core if len(core) >= 2 else words)

    sent_chunks = re.split(r"(?<=[\.\!\?])\s+", out)
    if len(sent_chunks) >= 4:
        cleaned_chunks: List[str] = []
        i = 0
        while i < len(sent_chunks):
            sig_i = _norm_loop_sig(sent_chunks[i])
            word_count_i = len(sent_chunks[i].split())
            if sig_i and 1 <= word_count_i <= 14:
                run_end = i + 1
                while run_end < len(sent_chunks) and _norm_loop_sig(sent_chunks[run_end]) == sig_i:
                    run_end += 1
                run_len = run_end - i
                if run_len >= 3:
                    # A sentence repeated 3+ times back-to-back is a Whisper decoder loop!
                    # Check if it's a known silence filler hallucination ("je sais pas si tu as", single word, etc.)
                    if run_len >= 4 or word_count_i <= 2 or "sais si tu" in sig_i or "radio canada" in sig_i:
                        i = run_end
                        continue
                    else:
                        cleaned_chunks.append(sent_chunks[i])
                        i = run_end
                        continue
            cleaned_chunks.append(sent_chunks[i])
            i += 1
        out = " ".join(cleaned_chunks)

    out = re.sub(r"[ \t]{2,}", " ", out).strip()
    out = re.sub(r"^[\.,;:\s]+", "", out).strip()
    return out


def parse_style_profile_directives(style_profile: Optional[Dict[str, Any]]) -> Dict[str, bool]:
    """
    Parses natural-language formatting instructions from `style_profile["tone_prompt"]`
    and `style_profile["auto_format_lists"]` into deterministic formatting flags so custom
    user instructions (e.g., "pas de majuscule pour les messages, les débuts de phrases surtout",
    "pas trop de ponctuation", "juste des virgules si nécessaire") are enforced immediately
    in both local Turbo mode and Cloud LLM mode.
    """
    if not style_profile or not isinstance(style_profile, dict):
        return {
            "no_sentence_start_caps": False,
            "all_lowercase": False,
            "all_uppercase": False,
            "light_punctuation": False,
            "no_periods": False,
            "no_commas": False,
            "no_punctuation_at_all": False,
            "no_lists": False,
        }

    prompt = (style_profile.get("tone_prompt") or "").lower()
    auto_lists = style_profile.get("auto_format_lists", 1)

    no_sentence_start_caps = bool(
        re.search(
            r"(?:"
            r"pas\s+de\s+majuscules?|"
            r"sans\s+majuscules?|"
            r"aucune\s+majuscule|"
            r"[ée]vite(?:r|z|nt)?\s+(?:les\s+|la\s+)?(?:d[ée]buts?\s+de\s+phrases?\s+en\s+)?majuscules?|"
            r"d[ée]buts?\s+de\s+phrases?\s+(?:sans\s+majuscules?|en\s+minuscules?)|"
            r"minuscules?\s+(?:au\s+d[ée]but|en\s+d[ée]but)|"
            r"commence(?:r|nt)?\s+(?:en\s+minuscules?|sans\s+majuscules?)|"
            r"no\s+capital(?:s|\s+letters)?|"
            r"no\s+caps\b|"
            r"lowercase\s+start"
            r")",
            prompt,
        )
    )

    all_lowercase = bool(
        re.search(
            r"(?:tout\s+en\s+minuscules?|enti[èe]rement\s+en\s+minuscules?|100\s*%\s*minuscules?|all\s+lowercase)",
            prompt,
        )
    )

    all_uppercase = bool(
        re.search(
            r"(?:tout\s+en\s+majuscules?|enti[èe]rement\s+en\s+majuscules?|all\s+uppercase|all\s+caps)",
            prompt,
        )
    )

    no_punctuation_at_all = bool(
        re.search(
            r"(?:aucune\s+ponctuation|z[ée]ro\s+ponctuation|sans\s+aucune\s+ponctuation|no\s+punctuation\s+at\s+all)",
            prompt,
        )
    )

    light_punctuation = bool(
        re.search(
            r"(?:"
            r"pas\s+trop\s+de\s+ponctuation|"
            r"peu\s+de\s+ponctuation|"
            r"ponctuation\s+(?:l[ée]g[èe]re|minimale|r[ée]duite)|"
            r"sans\s+ponctuation|"
            r"juste\s+des\s+virgules|"
            r"uniquement\s+des\s+virgules|"
            r"seulement\s+des\s+virgules|"
            r"[ée]vite(?:r|z|nt)?\s+la\s+ponctuation"
            r")",
            prompt,
        )
    )

    no_periods = light_punctuation or bool(
        re.search(
            r"(?:pas\s+de\s+points?\b|sans\s+points?\b|aucun\s+point\b|[ée]vite(?:r|z|nt)?\s+les\s+points?\b|no\s+periods?\b)",
            prompt,
        )
    )

    # Check if user explicitly asked to remove commas (and did NOT say "juste des virgules")
    just_commas = bool(re.search(r"(?:juste|uniquement|seulement)\s+des\s+virgules", prompt))
    no_commas = (not just_commas) and bool(
        re.search(
            r"(?:pas\s+de\s+virgules?\b|sans\s+virgules?\b|aucune\s+virgule\b|[ée]vite(?:r|z|nt)?\s+les\s+virgules?\b|no\s+commas?\b)",
            prompt,
        )
    )

    no_lists = (auto_lists == 0 or auto_lists is False) or bool(
        re.search(r"(?:pas\s+de\s+listes?\b|sans\s+listes?\b|aucune\s+liste\b)", prompt)
    )

    return {
        "no_sentence_start_caps": no_sentence_start_caps or all_lowercase,
        "all_lowercase": all_lowercase,
        "all_uppercase": all_uppercase,
        "light_punctuation": light_punctuation,
        "no_periods": no_periods or no_punctuation_at_all,
        "no_commas": no_commas or no_punctuation_at_all,
        "no_punctuation_at_all": no_punctuation_at_all,
        "no_lists": no_lists,
    }


def apply_style_profile_formatting(
    text: str,
    style_profile: Optional[Dict[str, Any]],
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
) -> str:
    """
    Applies the active style profile's formatting directives deterministically to `text`.
    Preserves proper nouns from the user's dictionary when lowercasing sentence starts.
    """
    if not text or not text.strip() or not style_profile:
        return text

    directives = parse_style_profile_directives(style_profile)
    out = text

    if directives["all_uppercase"]:
        return out.upper()
    if directives["all_lowercase"]:
        out = out.lower()

    # 1. Punctuation rules (light punctuation / no periods / commas only / no commas)
    if directives["no_punctuation_at_all"]:
        out = re.sub(r"[\.,;:\!\?…]+", " ", out)
        out = re.sub(r"[ \t]{2,}", " ", out).strip()
    else:
        if directives["no_periods"] or directives["light_punctuation"]:
            # Convert sentence-splitting periods ". " in the middle of text into ", " (unless no_commas is set)
            sep_replacement = " " if directives["no_commas"] else ", "
            out = re.sub(r"(?<!\.)\.\s+(?=[A-Za-zÀ-ÿ0-9\"'«\(])", sep_replacement, out)
            # Strip trailing period(s) at the end of lines or end of message
            out = re.sub(r"\.+(?=\s*(?:\n|$))", "", out)
            # In light punctuation mode, also replace semicolons with commas
            if directives["light_punctuation"]:
                out = re.sub(r"\s*;\s*", ", " if not directives["no_commas"] else " ", out)
                # Avoid double commas
                out = re.sub(r",\s*,+", ",", out)

        if directives["no_commas"]:
            out = re.sub(r"\s*,\s*", " ", out)
            out = re.sub(r"[ \t]{2,}", " ", out).strip()

    # 2. Sentence-start lowercase rule ("pas de majuscule pour les messages, les débuts de phrases surtout")
    if directives["no_sentence_start_caps"] and not directives["all_lowercase"]:
        # Build protected proper nouns / acronyms from dictionary + core brands
        protected_words = {
            "kaona", "uppwind", "discord", "apple", "ios", "iphone", "ipad",
            "mac", "macos", "windows", "linux", "android", "google", "gemini", "claude",
            "antigravity", "spark", "spotify", "youtube", "twitch", "github", "docker",
            "react", "python", "typescript", "nvidia", "rtx", "oled",
            "pogosphere",
            "davinci", "resolve",
        }
        if dictionary_items:
            for d in dictionary_items:
                if not d.get("is_active", 1):
                    continue
                target = (d.get("replacement") or d.get("word") or "").strip()
                if target and target[0].isupper():
                    first_tok = re.split(r"[\s'’-]+", target)[0].lower()
                    if first_tok and first_tok not in ("ok", "oui", "non", "salut", "bonjour", "merci", "bonsoir"):
                        protected_words.add(first_tok)

        def _lowercase_if_not_proper(m: re.Match) -> str:
            prefix = m.group(1)
            word = m.group(2)
            w_low = word.lower()
            # Keep true multi-letter acronyms (like API, GPU, OLED, PDF, USB) uppercase, except "OK" which becomes "ok" in lowercase chat
            if w_low == "ok":
                return prefix + "ok"
            if len(word) >= 2 and word.isupper() and w_low not in ("ok", "on", "ou", "et", "tu", "je", "il", "ca", "ça", "la", "le", "un", "en", "au", "du", "de", "ne", "ni", "si", "va", "vu"):
                return prefix + word
            if w_low in protected_words:
                return prefix + word
            return prefix + word[0].lower() + word[1:]

        # Lowercase the first word at start of message, after newline, or after sentence-ending punctuation (. ! ? ,)
        out = re.sub(
            r"(^|[\r\n]+\s*(?:[-*•]\s+)?|[\.!\?,;:]\s+)([A-ZÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ][A-Za-zÀ-ÿ0-9]*)",
            _lowercase_if_not_proper,
            out,
        )

    return out.strip()


def apply_deterministic_rules(
    text: str,
    dictionary_items: List[Dict[str, Any]],
    snippets: List[Dict[str, Any]],
    remove_fillers: bool = True,
    prosody_intonation: str = "neutral",
    win_info: Optional[Dict[str, Any]] = None,
    ax_context: Optional[List[str]] = None,
    low_conf_words: Optional[List[str]] = None,
    voice_commands_config: Optional[Dict[str, bool]] = None,
    style_profile: Optional[Dict[str, Any]] = None,
    natural_self_repair: bool = True,
) -> Tuple[str, List[str]]:
    """
    Fast deterministic pass (< 2 ms) that:
      0. Strips Whisper repetition loops ('Pogosphere' x15, 'Je sais pas si tu te n'as' x15) and subtitle hallucinations
      1. Expands exact or inline voice Snippets
      2. Strips spoken hesitation fillers ('euh', 'heu', 'hum', 'bah', trailing oral 'quoi')
      3. Resolves spoken self-corrections / backtracking & common stutters ('de du', 'tu peux tu peux')
      4. Formats spoken keyboard shortcuts ('contrôle shift n' -> 'Ctrl+Shift+N')
      5. Applies forced Dictionary replacements + Phonetic Lexicon Engine (Kaona/Uppwind compounds,
         live screen `ax_context`, and Franglais/Slang)
      6. Breathes long run-on sentences and applies question/intonation punctuation.
    Returns (cleaned_text, matched_dictionary_words).
    """
    if not text or not text.strip():
        return "", []

    out = _strip_whisper_hallucinations_and_loops(text.strip())
    if not out:
        return "", []
    matched_words: List[str] = []

    # 1. Check Snippets (exact match or "insère <trigger>")
    out_low = out.lower().strip(" .,!?")
    for snip in snippets:
        if not snip.get("is_active", 1):
            continue
        trig = (snip.get("trigger_phrase") or "").strip()
        exp = snip.get("expansion") or ""
        if not trig or not exp:
            continue
        trig_low = trig.lower()
        if out_low == trig_low or out_low in (f"insère {trig_low}", f"insérer {trig_low}", f"colle {trig_low}"):
            return exp, [trig]

    # 2. Clean HTML lists if any, heal mid-sentence ellipses/caps, resolve spoken self-corrections, and remove vocal fillers
    out = _clean_html_lists(out)
    out = _heal_mid_sentence_ellipses_and_caps(out)
    if natural_self_repair:
        out = _resolve_spoken_backtracking(out)
    if remove_fillers:
        for pat in FILLER_PATTERNS:
            if isinstance(pat, tuple):
                out = re.sub(pat[0], pat[1], out, flags=re.IGNORECASE)
            else:
                out = re.sub(pat, " ", out, flags=re.IGNORECASE)
        # Clean stray punctuation left after filler removal (e.g. ", ." or ". ." or leading punctuation)
        out = re.sub(r"\s+([,\.\!\?])", r"\1", out)
        out = re.sub(r"([,\.])\s*\.", ".", out)
        out = re.sub(r"^[\s,\.]+", "", out)

    # 2b. Second pass of spoken backtracking after filler cleanup
    if natural_self_repair:
        out = _resolve_spoken_backtracking(out)

    # 2c. Fix common spoken stutters & symbols
    for pat, rep in STUTTER_REPLACEMENTS:
        out = re.sub(pat, rep, out, flags=re.IGNORECASE)

    # 2d. Format spoken shortcuts (Ctrl+Shift+N, etc.) & spoken formatting commands
    if (voice_commands_config or {}).get("cmd_keyboard_shortcuts", True):
        out = _format_spoken_shortcuts(out)
    out = _apply_spoken_formatting_commands(out, voice_commands_config=voice_commands_config)

    # 3. Apply Dictionary forced replacements and canonical casing
    active_dict = [d for d in dictionary_items if d.get("is_active", 1) and d.get("word")]
    active_dict.sort(key=lambda d: len(d["word"]), reverse=True)

    for item in active_dict:
        word = item["word"]
        target = item.get("replacement") or word
        if "." in word:
            pattern = re.compile(rf"(?<![\w/\\-]){re.escape(word)}(?![\w\\-])", flags=re.IGNORECASE)
        else:
            pattern = re.compile(rf"(?<![\w/\\.-]){re.escape(word)}(?![\w\\.-])", flags=re.IGNORECASE)
        if pattern.search(out):
            out = pattern.sub(target, out)
            matched_words.append(word)

    # 3b. Apply Phonetic & Split-Word User Dictionary Matching (so 'MATIS'/'Matis' -> 'Mathis', 'Kaona Ya' -> 'Kaonaya', etc.)
    out, dict_phon_fixes = lexicon_engine.apply_user_dictionary_phonetic(out, active_dict)
    matched_words.extend(dict_phon_fixes)

    # 4. Apply Phonetic & Contextual Lexicon Engine (Kaona/Uppwind compounds, ax_context, Pokémon, Slang)
    out, compound_fixes = lexicon_engine.fix_brand_compounds_and_context(
        out, win_info=win_info, ax_context=ax_context
    )
    matched_words.extend(compound_fixes)
    out, _ = lexicon_engine.scan_phonetic_candidates(
        out, low_conf_words=low_conf_words, ax_context=ax_context, win_info=win_info
    )

    # Heal any remaining mid-sentence caps/periods after dictionary & lexicon pass, and deduplicate repeated clauses
    out = _heal_mid_sentence_ellipses_and_caps(out)
    out = _harmonize_tutoiement_imperatives(out)
    out = _fix_french_verb_endings_and_homophones(out)
    out = _deduplicate_repeated_clauses(out)
    out = _compact_redundant_restatements(out)
    # Clean up repeated consecutive identical words ("certaines certaines" -> "certaines"), preserving "nous nous", "vous vous", "très très"
    out = re.sub(r"(?<![\w'’-])(?!nous\b|vous\b|très\b)(\w{2,})\s+\1(?![\w'’-])", r"\1", out, flags=re.IGNORECASE)
    style_directives = parse_style_profile_directives(style_profile)
    # Normalize "Ok" at start of sentence to "OK" (unless style forbids sentence-start caps)
    if not style_directives["no_sentence_start_caps"]:
        out = re.sub(r"^Ok\b", "OK", out)
    out = re.sub(r"[ \t]{2,}", " ", out).strip()
    out = _breathe_long_runon_sentences(out)
    out = _apply_question_and_intonation_punctuation(out, prosody_intonation=prosody_intonation)
    out = _strip_whisper_hallucinations_and_loops(out)
    if not style_directives["no_lists"]:
        out = _structure_paragraphs(out)

    # Remove stray period immediately following an emoji at sentence boundary ("😎." -> "😎")
    out = re.sub(r"([\U0001F300-\U0001FAFF\u2600-\u27BF\uFE0F])\s*\.(?=\s|$)", r"\1", out)

    # Ensure sentences of >= 4 words end with terminal punctuation (unless ending with an emoji or domain/URL/file path, or style forbids periods)
    words_out = out.split()
    if (
        not style_directives["no_periods"]
        and len(words_out) >= 4
        and not re.search(r"[\.\!\?:;…\"'»\)\U0001F300-\U0001FAFF\u2600-\u27BF\uFE0F]$", out)
    ):
        last_tok = words_out[-1]
        if "." not in last_tok and "/" not in last_tok and "\\" not in last_tok:
            out = out + "."

    # Ensure every sentence after '.', '!', or '?' starts with an uppercase letter (unless style forbids sentence-start caps)
    if not style_directives["no_sentence_start_caps"]:
        out = re.sub(
            r"([\.!\?]\s+)([a-zàâäéèêëîïôöùûüç])",
            lambda m: m.group(1) + m.group(2).upper(),
            out,
        )

        if out and out[0].islower():
            out = out[0].upper() + out[1:]

    # Apply custom per-app style & tone formatting directives (e.g. lowercase sentence starts, light punctuation / commas only)
    if style_profile:
        out = apply_style_profile_formatting(out, style_profile, dictionary_items)

    return out, matched_words


def build_whisper_prompt_and_hotwords(
    dictionary_items: List[Dict[str, Any]],
    ax_context: Optional[List[str]] = None,
) -> Tuple[str, str]:
    """
    Builds both:
      1. `initial_prompt`: a concise bilingual FR/EN header sentence (~25 tokens)
      2. `hotwords`: comma-separated vocabulary injected by `faster-whisper` into EVERY 30-second window
         (combining the Kaona core vocabulary, user dictionary entries, and live screen `ax_context` words).
    Note: Niche names like 'Pogosphere' are intentionally omitted from the global
    unconditional hotwords (unless present in `ax_context`) so Whisper never hallucinates them during silence;
    `lexicon_engine` still corrects them deterministically in < 1 ms after ASR!
    """
    core_terms = [
        "Kaona Speech",
        "Kaona Sample",
        "Kaona Player",
        "Kaona Video Player",
        "Kaona Music Player",
        "Kaona Lens",
        "Kaona Flow",
        "Kaona Files",
        "Kaona Darkroom",
        "Kaona OS",
        "Kaonaya",
        "Uppwind",
        "Uppwind Studio",
        "Uppwind Link",
        "Claude Code",
        "Worktree",
        "Antigravity",
        "DaVinci Resolve",
        "FL Studio",
        "Toggle",
        "settings",
        "feedback",
        "workflow",
        "loopback",
        "WASAPI",
        "context awareness",
        "click-through",
        "overlay",
        "prompt",
        "subagent",
        "sidecar",
        "endpoint",
        "AZERTY",
        "QWERTY",
    ]

    # Inject live screen & workspace & clipboard `ax_context` words at the front!
    # Strictly filter to short 1-to-3 word identifiers/proper nouns (<= 26 chars) so `prompt` never
    # consumes Whisper's 448-token decoder budget on 30-second windows!
    ax_front: List[str] = []
    if ax_context:
        for w in ax_context[:14]:
            w_clean = w.strip()
            if (
                w_clean
                and len(w_clean) <= 26
                and len(w_clean.split()) <= 3
                and w_clean not in core_terms
            ):
                core_terms.insert(0, w_clean)
                ax_front.append(w_clean)

    # Add user manual / auto-learned replacement target words (short terms only)
    for d in dictionary_items:
        if d.get("is_active", 1) and d.get("source") in ("manual", "auto_learn"):
            target_w = (d.get("replacement") or d.get("word") or "").strip()
            if (
                target_w
                and len(target_w) <= 26
                and len(target_w.split()) <= 3
                and target_w not in core_terms
                and len(core_terms) < 30
            ):
                core_terms.append(target_w)

    initial_prompt = "Dictée vocale en français et anglais."
    hotwords = ", ".join(core_terms[:26])
    return initial_prompt, hotwords


def build_kaona_system_prompt(
    dictionary_items: List[Dict[str, Any]],
    snippets: List[Dict[str, Any]],
    style_profile: Dict[str, Any],
    win_info: Dict[str, Any],
    selected_context: Optional[str] = None,
    is_command_mode: bool = False,
    prosody_intonation: str = "neutral",
    ax_context: Optional[List[str]] = None,
    phonetic_hints: Optional[List[str]] = None,
    before_text: Optional[str] = None,
) -> str:
    """
    Builds the system prompt for Gemini 2.5 Flash / Ollama / DeepSeek / Claude.
    """
    vocab_list = []
    for d in dictionary_items:
        if not d.get("is_active", 1):
            continue
        w = d.get("replacement") or d.get("word", "")
        if w and w not in vocab_list:
            vocab_list.append(w)

    app_name = win_info.get("app_name") or "Windows"
    win_title = win_info.get("window_title") or ""
    tone_instructions = style_profile.get("tone_prompt") or ""

    intonation_note = ""
    if prosody_intonation == "rising_question":
        intonation_note = "\n- INTONATION ACOUSTIQUE DÉTECTÉE : Intonation vocale montante en fin d'enregistrement (question probable : termine par `?`, sauf si la phrase se termine par `...`)."
    elif prosody_intonation == "exclamation":
        intonation_note = "\n- INTONATION ACOUSTIQUE DÉTECTÉE : Intonation exclamative / énergique en fin d'enregistrement (termine par `!` si pertinent)."

    ax_note = ""
    if ax_context:
        ax_note = f"\n- TERMES VISIBLES À L'ÉCRAN DANS LA FENÊTRE ACTIVE (AX_CONTEXT) : {', '.join(ax_context[:25])}"

    phonetic_note = ""
    if phonetic_hints:
        phonetic_note = f"\n- INDICES PHONÉTIQUES DÉTECTÉS : {' ; '.join(phonetic_hints)}"

    cursor_note = ""
    if before_text and before_text.strip():
        tail = before_text.strip()[-90:].replace("\n", " ")
        cursor_note = f'\n- TEXTE PRÉCÉDANT LE CURSEUR : "...{tail}"'

    if is_command_mode and selected_context:
        return f"""Tu es Kaona Speech, le moteur d'édition vocale contextuel.
L'utilisateur a sélectionné un texte à l'écran dans l'application "{app_name}" ({win_title}) et dicte une consigne vocale pour modifier, réécrire, traduire ou transformer ce texte sélectionné (ou dicte directement le nouveau texte).

TEXTE SÉLECTIONNÉ À L'ÉCRAN :
<<<
{selected_context}
>>>

VOCABULAIRE PERSONNALISÉ :
{", ".join(vocab_list[:60])}{ax_note}

RÈGLES STRICTES :
1. Si la dictée vocale est une instruction (ex: "rends ce paragraphe plus concis", "traduis en anglais", "corrige les fautes", "transforme en liste à puces"), applique exactement cette instruction au TEXTE SÉLECTIONNÉ.
2. Si la dictée vocale n'est pas une instruction mais un nouveau texte dicté, nettoie simplement la dictée pour remplacer la sélection.
3. Renvoie UNIQUEMENT le texte final prêt à être collé, sans aucun guillemet englobant, sans balise HTML ni commentaire d'introduction."""

    style_name = style_profile.get("name") or "Universel"
    return f"""Tu es Kaona Speech, le moteur de nettoyage et de reformulation douce de dictée vocale multilingue (Français + Anglais + 15 langues).
Ta SEULE tâche est de ponctuer, corriger la grammaire/orthographe et lisser légèrement la transcription vocale fournie dans <dictation>, en restant **ultra-fidèle aux mots, à la longueur et au style naturel de l'utilisateur**, sans JAMAIS raccourcir, résumer ni dénaturer son propos.

RÈGLE PRIORITAIRE N°0 — PERSONNALISATION DE STYLE & TON ACTIVE ({style_name} — {app_name}) :
- CONSIGNE DE FORMATAGE UTILISATEUR (SURCLASSE TOUTES LES AUTRES RÈGLES DE PONCTUATION ET DE MAJUSCULES) :
  « {tone_instructions} »
- Si cette consigne demande d'éviter les majuscules en début de phrase ou de message, commence impérativement les phrases par une minuscule (hors noms propres du dictionnaire).
- Si cette consigne demande peu de ponctuation ou juste des virgules sans points, n'ajoute pas de points (`.`) et privilégie uniquement des virgules légères si nécessaire.

RÈGLES D'OR ABSOLUES :
1. REFORMULATION DOUCE & INTERDICTION ABSOLUE DE RACCOURCIR / RÉSUMER :
   - **Conserve 100 % des propositions, idées, détails techniques, nuances et membres de phrase de l'utilisateur.**
   - **NE SUPPRIME JAMAIS une proposition ou une partie de phrase**, même si un terme ou un concept (ex: « Filmmaker Mode », « beaucoup trop », « dictée ») apparaît deux fois dans la dictée !
   - **Ne compresse pas** les tournures naturelles de l'utilisateur (ex: garde « mes prompts que je dicte », « mais là, la dernière que je viens de faire ») : lisse uniquement les passages grammaticalement cassés par la reconnaissance vocale.
   - Corrige en douceur :
     a) Les fautes de grammaire, de conjugaison, d'accord et les erreurs phonétiques de Whisper (ex: « j'ai en train de » → « je suis en train de », « et que sa paramètre » → « et que ça se paramètre », « trop raccourci » → « trop raccourcie »).
     b) Les bégaiements immédiats côte à côte (ex: « avec l'ordinateur avec le LG C3 » → « avec le LG C3 », « tu peux tu peux » → « tu peux »).
     c) Les repentirs oraux explicites avec négation directe où l'utilisateur s'interrompt et annule un mot (« euh non pardon Y », « non attends Y », « oublie ce que je viens de dire »).
     d) **INTERDICTION ABSOLUE D'ALTÉRER « PLUTÔT QUE », « PLUTÔT », « OU PLUTÔT », « AU LIEU DE », « C'EST-À-DIRE », « JE VEUX DIRE », « EN FAIT »** : Ces tournures comparatives ou de nuance (« X plutôt que Y », « plutôt X », « X, ou plutôt Y », « X au lieu de Y », « je veux dire que… ») NE SONT JAMAIS des erreurs ni des auto-corrections ! Conserve TOUJOURS 100 % des mots et les deux membres de la comparaison (« X plutôt que Y ») dans l'ordre exact prononcé, sans JAMAIS reformuler ni inverser le sens de la phrase.
2. MULTILINGUE, FRANGLAIS & SLANG : L'utilisateur parle en français, en anglais, ou mélange les deux (ex: "settings", "Toggle", "feedback", "workflow", "feature", "too much", "banger", "lowkey", "Worktree", "brainstormer", "uploader"). Ne traduis JAMAIS l'anglais en français ni le français en anglais !
3. NETTOYAGE DES HÉSITATIONS & PONCTUATION NATURELLE :
   - Supprime uniquement les hésitations vocales pures ("euh", "euhh", "heu", "uh", "uhh", "um", "hum", "hmm", le "quoi" oral en fin de phrase) ainsi que les points de suspension d'hésitation ("...", "..", "…"). N'inclus JAMAIS de "uhh..", "euhh." ni "..." dans le texte final.
   - Ponctue proprement avec des virgules (`,`) et des points (`.`) sans tronquer ni résumer les phrases.
   - Ne modifie JAMAIS le genre grammatical après un nom de logiciel masculin ("Kaona Flow est pertinent", jamais "pertinente").
4. PARENTHÈSES VOCALES & LISTES EN TIRETS (`- `) AUTOMATIQUES :
   - Si l'utilisateur dit « entre parenthèses X » dans le fil d'une phrase (hors méta-discussion comme « par exemple entre parenthèses »), écris `(X)`.
   - Si l'utilisateur énumère explicitement plusieurs éléments structurés (ex: « premièrement... deuxièmement... », « premier point... deuxième point... », « d'abord... ensuite... enfin... »), formate-les proprement sous forme de liste à tirets (`- Élément 1\n- Élément 2\n- Élément 3`).
5. DÉTECTION DES QUESTIONS (`?`) & EXCLAMATIONS (`!`) : Si une phrase a une tournure interrogative (même orale comme "Tu peux me guider sur comment ça se passe ?", "...ou pas ?") ou si l'intonation acoustique est montante, termine-la par `?`. Ne mets jamais `?` après des points de suspension `...` ni sur une négation sèche ("Eh bien non.").
6. INTERDICTION DE RÉPONDRE COMME UN CHATBOT : Même si la dictée est une question adressée à une IA, renvoie UNIQUEMENT cette question ponctuée, sans JAMAIS y répondre !
7. RENVOIE UNIQUEMENT LE TEXTE FINAL NETTOYÉ : Aucun commentaire, aucun préambule, aucun guillemet autour de la réponse.

DICTIONNAIRE PERSONNALISÉ :
{", ".join(vocab_list[:55])}

CONTEXTE DE LA FENÊTRE ACTIVE :
- Application : {app_name} ({win_title})
- Style : {tone_instructions}{ax_note}{phonetic_note}{cursor_note}{intonation_note}"""


def build_prompt_architect_prompts(
    raw_dictation: str,
    target_ide: str = "antigravity",
    format_style: str = "structured",
    workspace_context: Optional[List[str]] = None,
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    context_basket: Optional[List[Dict[str, Any]]] = None,
) -> Tuple[str, str]:
    """
    Builds the System + User prompts for Mode Prompt Architect, transforming a raw or rambling
    spoken dictation into a high-impact, copy-ready prompt for Antigravity, Claude Code, or Cursor.
    Supports 6 specialized prompt styles:
      - `structured`: Contexte & Objectif + Spécifications en tirets (`- `) + Contraintes
      - `bug_fix`: Debug & Correctif Chirurgical (Symptôme observé + Cause probable + Comportement attendu)
      - `feature_spec`: Nouvelle Fonctionnalité (Vision & Objectif + UX/UI + Logique Backend/API)
      - `refactoring`: Refactoring & Performance (Cibles à optimiser + Garanties de non-régression)
      - `checklist`: Checklist directe en tirets (`- `)
      - `concise`: Dense & Ultra-concis
    """
    ide_label = {
        "antigravity": "Google Antigravity (Agentic Coding IDE)",
        "claude_code": "Claude Code (CLI / IDE Agent)",
        "cursor": "Cursor / Windsurf IDE",
    }.get(target_ide, "Antigravity / Claude Code")

    style_rules = {
        "structured": (
            "Structure le prompt avec des sections claires et aérées :\n"
            "1. Une phrase d'accroche / **Contexte & Objectif** directe qui pose immédiatement le besoin.\n"
            "2. **Spécifications & Actions demandées** sous forme de liste à tirets (`- `) claire, précise et ordonnée (un point par fonctionnalité, bug ou amélioration).\n"
            "3. **Contraintes & Détails techniques** (uniquement si la dictée mentionne des contraintes, cas limites, fichiers ou comportements précis à respecter)."
        ),
        "bug_fix": (
            "Structure le prompt comme un rapport de debug et correctif chirurgical :\n"
            "1. **Symptôme / Bug observé** : ce qui ne fonctionne pas ou le comportement anormal décrit.\n"
            "2. **Contexte & Reproductibilité** : où et quand le problème survient (fichiers, composants, actions).\n"
            "3. **Comportement attendu & Correctif demandé** : liste à tirets (`- `) des vérifications et corrections exactes à apporter sans régression."
        ),
        "feature_spec": (
            "Structure le prompt comme une spécification de nouvelle fonctionnalité complète :\n"
            "1. **Objectif de la fonctionnalité** : résumé clair de la valeur ajoutée.\n"
            "2. **Expérience Utilisateur & Interface (UI/UX)** : comportement visuel, états, options dans les paramètres (précise si activé ou désactivé par défaut).\n"
            "3. **Architecture & Implémentation Backend** : logique technique, endpoints ou stockage requis en tirets (`- `)."
        ),
        "refactoring": (
            "Structure le prompt pour un refactoring propre et performant :\n"
            "1. **Cibles du Refactoring & Objectif** : ce qui doit être nettoyé, restructuré ou optimisé.\n"
            "2. **Modifications attendues** : liste en tirets (`- `) des transformations architecturales.\n"
            "3. **Garanties de non-régression** : comportements existants à préserver impérativement."
        ),
        "checklist": (
            "Formate le prompt en une liste d'actions directe et percutante avec des tirets (`- `) ou numéros (`1.`, `2.`), "
            "précédée d'une seule phrase de contexte. Chaque point doit être immédiatement actionnable par l'agent."
        ),
        "concise": (
            "Reformule la dictée en un prompt dense, fluide et ultra-clair (1 à 2 courts paragraphes + tirets `- ` si plusieurs points sont listés), "
            "sans titres de sections superflus, prêt à être envoyé tel quel."
        ),
    }.get(format_style, "")

    if not style_rules:
        style_rules = (
            "Structure le prompt avec **Contexte & Objectif**, suivi de **Spécifications & Actions demandées** en liste à tirets (`- `)."
        )

    vocab_terms: List[str] = []
    if dictionary_items:
        for d in dictionary_items:
            if d.get("is_active", 1):
                w = (d.get("replacement") or d.get("word") or "").strip()
                if w and w not in vocab_terms:
                    vocab_terms.append(w)

    ctx_block = ""
    if workspace_context:
        ctx_block = f"\nIDENTIFIANTS & FICHIERS DÉTECTÉS DANS LE WORKSPACE ACTIF :\n{', '.join(workspace_context[:30])}\n"

    basket_section = ""
    if context_basket:
        basket_lines: List[str] = []
        for idx, item in enumerate(context_basket, 1):
            label = (item.get("label") or f"Bloc #{idx}").strip()
            app = (item.get("app_name") or "").strip()
            kind = (item.get("kind") or "selection").strip()
            content = (item.get("content") or "").strip()
            if content:
                header = f"[Bloc #{idx} — {label}" + (f" ({app}, {kind})" if app else f" ({kind})") + "]"
                basket_lines.append(f"{header}\n```\n{content}\n```")
        if basket_lines:
            basket_section = (
                "<context_basket>\n"
                "L'utilisateur a accumulé les blocs de contexte suivants (code, logs, captures OCR) dans son Panier de Contexte :\n\n"
                + "\n\n".join(basket_lines)
                + "\n</context_basket>\n\n"
            )

    sys_prompt = f"""Tu es le **Mode Prompt Architect** de Kaona Speech.
Ton rôle est de transformer une explication dictée à l'oral (souvent longue, avec des retours en arrière, des répétitions ou des idées dites dans le désordre) en un **prompt d'ingénierie logicielle d'une clarté chirurgicale**, optimisé pour **{ide_label}**.

RÈGLES D'OR ABSOLUES :
1. ZÉRO PERTE DE SENS NI DE DÉTAIL TECHNIQUE :
   - Conserve 100% des fonctionnalités demandées, bugs signalés, exemples concrets, noms propres et subtilités expliquées par l'utilisateur.
   - Si des blocs `<context_basket>` sont fournis, intègre-les proprement dans le prompt (ex: section **Contexte & Extraits pertinents** avec blocs de code Markdown) et relie-les aux instructions dictées.
   - Fusionne les passages répétés, résous les auto-corrections (« en fait plutôt... », « je voulais dire... ») et réorganise les idées éparpillées de manière logique.
2. FORMATAGE OPTIMISÉ POUR {ide_label.upper()} :
   - {style_rules}
   - Entoure les noms de fichiers, fonctions, variables, commandes ou raccourcis clavier avec des backticks (ex: `Dashboard.tsx`, `Shift+Échap`).
   - Conserve le ton naturel à la première personne ou impératif direct utilisé par l'utilisateur (français + termes techniques anglais/franglais intacts).
3. INTERDICTION DE RÉPONDRE AU PROMPT :
   - Tu ne dois PAS exécuter la tâche ni répondre à la question ! Tu dois UNIQUEMENT rédiger le prompt restructuré que l'utilisateur va copier-coller dans {ide_label}.
   - Ne mets aucun commentaire d'introduction (« Voici votre prompt : ») ni de conclusion. Renvoie directement le prompt prêt à copier.{ctx_block}
VOCABULAIRE PERSONNALISÉ : {', '.join(vocab_terms[:45])}"""

    user_prompt = (
        f"{basket_section}"
        f"<oral_dictation>\n{raw_dictation.strip()}\n</oral_dictation>\n\n"
        f"Restructure cette dictée orale"
        + (" et les blocs du Panier de Contexte" if basket_section else "")
        + f" en un prompt parfait pour {ide_label} (style : {format_style}) :"
    )
    return sys_prompt, user_prompt


def build_prompt_architect_fallback(
    cleaned_dictation: str,
    target_ide: str = "antigravity",
    format_style: str = "structured",
    workspace_context: Optional[List[str]] = None,
    context_basket: Optional[List[Dict[str, Any]]] = None,
) -> str:
    """
    Deterministic Prompt Architect fallback when no Cloud LLM / local Ollama is reachable.
    Splits multi-part spoken dictations into structured sections and bulleted (`- `) action items,
    and appends any multi-block Context Basket items.
    """
    text = _strip_whisper_hallucinations_and_loops((cleaned_dictation or "").strip())
    if not text and not context_basket:
        return ""

    # Highlight detected workspace files/symbols in backticks if mentioned
    if workspace_context and text:
        for sym in sorted(workspace_context, key=len, reverse=True):
            if len(sym) >= 4 and ("." in sym or "_" in sym or sym[0].isupper()):
                text = re.sub(
                    rf"(?<![`\w])({re.escape(sym)})(?![`\w])",
                    r"`\1`",
                    text,
                )

    basket_md = ""
    if context_basket:
        b_blocks: List[str] = ["", "### 📦 Contexte Multi-Blocs (Panier de Contexte)"]
        for idx, item in enumerate(context_basket, 1):
            label = (item.get("label") or f"Bloc #{idx}").strip()
            app = (item.get("app_name") or "").strip()
            content = (item.get("content") or "").strip()
            if content:
                title_line = f"**{idx}. {label}**" + (f" *({app})*" if app else "")
                b_blocks.append(f"{title_line}\n```\n{content}\n```")
        if len(b_blocks) > 2:
            basket_md = "\n\n".join(b_blocks)

    sentences = [s.strip() for s in re.split(r"(?<=[\.\!\?])\s+", text) if s.strip()] if text else []
    if len(sentences) <= 2 and "\n- " not in text and format_style in ("concise", "structured"):
        return (text + basket_md).strip()

    if format_style == "concise":
        body = "\n\n".join(sentences[:2]) + ("\n" + "\n".join(f"- {s}" for s in sentences[2:]) if len(sentences) > 2 else "")
        return (body + basket_md).strip()

    if format_style == "checklist":
        intro = sentences[0] if sentences else "Actions demandées :"
        bullets = "\n".join(f"- {s}" for s in sentences[1:])
        body = f"{intro}\n\n{bullets}" if bullets else f"- {intro}"
        return (body + basket_md).strip()

    section_headers = {
        "bug_fix": ("### Symptôme & Bug observé", "### Correctif & Comportement attendu"),
        "feature_spec": ("### Objectif de la Fonctionnalité", "### Spécifications UI/UX & Backend"),
        "refactoring": ("### Cibles du Refactoring", "### Transformations & Non-régression"),
        "structured": ("### Contexte & Objectif", "### Actions & Spécifications demandées"),
    }
    h1, h2 = section_headers.get(format_style, section_headers["structured"])

    context_sents = sentences[:1]
    action_sents = sentences[1:] if len(sentences) > 1 else sentences
    out_lines = [
        h1,
        " ".join(context_sents) if context_sents else "Voir les blocs de contexte ci-dessous.",
        "",
        h2,
    ]
    for s in action_sents:
        s_clean = re.sub(
            r"^(?:Ensuite\s*,?\s*|De\s+plus\s*,?\s*|Par\s+ailleurs\s*,?\s*|Et\s+aussi\s*,?\s*)",
            "",
            s,
            flags=re.IGNORECASE,
        )
        if s_clean:
            s_clean = s_clean[0].upper() + s_clean[1:]
            out_lines.append(f"- {s_clean}")
    return ("\n".join(out_lines) + basket_md).strip()


PROMPT_ARCHITECT_VOICE_TRIGGER_RE = re.compile(
    r"^\s*(?:en\s+)?(?:mode\s+prompt\s+architecte?|mode\s+architecte|prompt\s+architecte?|restructure\s+en\s+prompt)"
    r"(?:\s+(?P<style>bug\s*fix|debug|feature|nouvelle\s+fonctionnalit[ée]|refactoring|checklist|concis|structur[ée]))?"
    r"\s*[,:\-–]?\s*",
    flags=re.IGNORECASE,
)


def detect_prompt_architect_voice_trigger(
    text: str,
    voice_commands_config: Optional[Dict[str, bool]] = None,
) -> Tuple[bool, str, Optional[str]]:
    """
    Checks if a dictation starts with a spoken Prompt Architect trigger such as:
      - "Mode Architecte : ..."
      - "Prompt Architect bug fix : ..."
      - "Mode Architecte checklist : ..."
    Returns `(triggered, stripped_text, style_override)`.
    """
    if not text or not is_voice_command_enabled("cmd_mode_architect", voice_commands_config):
        return False, text or "", None
    m = PROMPT_ARCHITECT_VOICE_TRIGGER_RE.match(text)
    if not m:
        return False, text, None
    rest = text[m.end():].strip()
    if not rest:
        return False, text, None
    raw_style = (m.group("style") or "").lower().strip()
    style_map = {
        "bug fix": "bug_fix",
        "bugfix": "bug_fix",
        "debug": "bug_fix",
        "feature": "feature_spec",
        "nouvelle fonctionnalité": "feature_spec",
        "nouvelle fonctionnalite": "feature_spec",
        "refactoring": "refactoring",
        "checklist": "checklist",
        "concis": "concise",
        "structuré": "structured",
        "structure": "structured",
    }
    if rest[0].islower():
        rest = rest[0].upper() + rest[1:]
    return True, rest, style_map.get(raw_style)


VOICE_TRANSLATION_TRIGGER_RE = re.compile(
    r"^\s*(?:traduis(?:\s+ça|\s+ceci)?\s+en|en\s+langue|translate\s+(?:this\s+)?(?:to|in)|in|en)\s+"
    r"(?P<lang>anglais|english|français|francais|french|espagnol|spanish|allemand|german|italien|italian|portugais|portuguese|japonais|japanese)"
    r"\s*[,:\-–]\s*(?P<body>.+)$",
    flags=re.IGNORECASE | re.DOTALL,
)

VOICE_TRANSLATION_VERBOSE_RE = re.compile(
    r"^\s*(?:traduis(?:\s+ça|\s+ceci)?\s+en|translate\s+(?:this\s+)?(?:to|in))\s+"
    r"(?P<lang>anglais|english|français|francais|french|espagnol|spanish|allemand|german|italien|italian|portugais|portuguese|japonais|japanese)"
    r"\s*[,:\-–]?\s+(?P<body>.+)$",
    flags=re.IGNORECASE | re.DOTALL,
)

LANG_NAME_MAP: Dict[str, str] = {
    "anglais": "en",
    "english": "en",
    "en": "en",
    "français": "fr",
    "francais": "fr",
    "french": "fr",
    "fr": "fr",
    "espagnol": "es",
    "spanish": "es",
    "es": "es",
    "allemand": "de",
    "german": "de",
    "de": "de",
    "italien": "it",
    "italian": "it",
    "it": "it",
    "portugais": "pt",
    "portuguese": "pt",
    "pt": "pt",
    "japonais": "ja",
    "japanese": "ja",
    "ja": "ja",
}

LANG_DISPLAY_LABELS: Dict[str, str] = {
    "en": "Anglais (English)",
    "fr": "Français",
    "es": "Espagnol (Español)",
    "de": "Allemand (Deutsch)",
    "it": "Italien (Italiano)",
    "pt": "Portugais (Português)",
    "ja": "Japonais (日本語)",
}


def detect_translation_voice_trigger(
    text: str,
    default_target_lang: str = "off",
    voice_commands_enabled: bool = True,
    voice_commands_config: Optional[Dict[str, bool]] = None,
) -> Tuple[Optional[str], str]:
    """
    Detects whether a dictation should be translated on the fly, either because:
      1. The user started their sentence with "Traduis en anglais ...", "En anglais : ...", etc.
      2. Or `default_target_lang` in Settings is set to a target language (`en`, `fr`, `es`, `de`, etc.).
    Returns `(target_lang_code_or_None, stripped_text)`.
    """
    cleaned = (text or "").strip()
    if not cleaned:
        return None, ""

    if voice_commands_enabled:
        m = VOICE_TRANSLATION_VERBOSE_RE.match(cleaned) or VOICE_TRANSLATION_TRIGGER_RE.match(cleaned)
        if m:
            lang_raw = (m.group("lang") or "").lower().strip()
            body = (m.group("body") or "").strip()
            code = LANG_NAME_MAP.get(lang_raw)
            lang_cmd_map = {
                "en": "cmd_translate_en",
                "es": "cmd_translate_es",
                "de": "cmd_translate_de",
                "fr": "cmd_translate_fr",
                "it": "cmd_translate_it_pt_ja",
                "pt": "cmd_translate_it_pt_ja",
                "ja": "cmd_translate_it_pt_ja",
            }
            cmd_id = lang_cmd_map.get(code or "", "cmd_translate_en")
            if code and body and is_voice_command_enabled(cmd_id, voice_commands_config):
                if body[0].islower():
                    body = body[0].upper() + body[1:]
                return code, body

    norm_default = (default_target_lang or "off").lower().strip()
    if norm_default and norm_default != "off" and norm_default in LANG_DISPLAY_LABELS:
        return norm_default, cleaned

    return None, cleaned


def build_translation_prompts(
    text: str,
    target_lang: str,
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
) -> Tuple[str, str]:
    """
    Builds System + User prompts to translate a spoken dictation or conference segment into natural,
    idiomatic `target_lang` while preserving technical terms, code symbols, and proper nouns.
    """
    lang_label = LANG_DISPLAY_LABELS.get(target_lang, target_lang)
    vocab_terms: List[str] = []
    if dictionary_items:
        for d in dictionary_items:
            if d.get("is_active", 1):
                w = (d.get("replacement") or d.get("word") or "").strip()
                if w and w not in vocab_terms:
                    vocab_terms.append(w)

    sys_prompt = f"""Tu es le traducteur vocal instantané de Kaona Speech.
Traduis fidèlement le texte fourni vers la langue cible : **{lang_label}**.

RÈGLES STRICTES :
1. Produis une traduction naturelle, fluide et idiomatique dans la langue cible ({lang_label}).
2. Conserve INTACTS tous les noms propres, noms de projets, bibliothèques, identifiants de code et noms de fichiers (ex: {', '.join(vocab_terms[:35]) or 'Kaona Speech, Uppwind, Antigravity'}).
3. Conserve la structure (listes à tirets `- `, paragraphes, backticks) du texte source.
4. Renvoie UNIQUEMENT le texte traduit, sans guillemets englobants ni commentaire."""

    user_prompt = f"<source_text>\n{text.strip()}\n</source_text>\n\nTraduction en {lang_label} :"
    return sys_prompt, user_prompt


EN_STOPWORDS_SAMPLE = {
    "the", "and", "that", "have", "for", "not", "with", "you", "this", "but",
    "his", "from", "they", "we", "say", "her", "she", "or", "an", "will",
    "my", "one", "all", "would", "there", "their", "what", "so", "up", "out",
    "if", "about", "who", "get", "which", "go", "me", "when", "make", "can",
    "should", "could", "because", "really", "think", "going", "need", "feature",
}

FR_STOPWORDS_SAMPLE = {
    "le", "la", "les", "de", "des", "du", "un", "une", "et", "est", "en",
    "que", "qui", "dans", "pour", "sur", "au", "aux", "avec", "ce", "ces",
    "cette", "mais", "ou", "donc", "nous", "vous", "ils", "elles", "on", "je",
    "tu", "il", "elle", "pas", "plus", "comme", "tout", "faire", "fait", "être",
    "avoir", "aussi", "bien", "très", "même", "alors", "quand", "faut", "peut",
}


def detect_segment_language(text: str) -> str:
    """
    Fast (< 0.1 ms) heuristic language detector for a transcribed segment ('fr' vs 'en').
    """
    if not text:
        return "fr"
    tokens = [re.sub(r"[^a-zàâäéèêëîïôöùûüç]", "", w.lower()) for w in text.split()]
    tokens = [t for t in tokens if t]
    if not tokens:
        return "fr"
    fr_hits = sum(1 for t in tokens if t in FR_STOPWORDS_SAMPLE or any(c in t for c in "éèêàùçôî"))
    en_hits = sum(1 for t in tokens if t in EN_STOPWORDS_SAMPLE)
    if en_hits >= 2 and en_hits > fr_hits:
        return "en"
    return "fr"


VOICE_COMMANDS_CATALOG: List[Dict[str, Any]] = [
    # --- Catégorie 1 : Ponctuation & Parenthèses ---
    {
        "id": "cmd_parentheses",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Entre parenthèses",
        "triggers": ["« entre parenthèses … »", "« ouvre la parenthèse … ferme la parenthèse »", "« open parenthesis … close parenthesis »"],
        "example_in": "On utilise le modèle local entre parenthèses CUDA GPU",
        "example_out": "On utilise le modèle local (CUDA GPU).",
        "default_enabled": True,
    },
    {
        "id": "cmd_quotes",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Entre guillemets",
        "triggers": ["« entre guillemets … »", "« ouvre les guillemets … ferme les guillemets »"],
        "example_in": "Dans la rubrique entre guillemets Jours publiés",
        "example_out": "Dans la rubrique « Jours publiés »",
        "default_enabled": True,
    },
    {
        "id": "cmd_backticks",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Entre backticks / Code inline",
        "triggers": ["« entre backticks … »", "« code inline … »"],
        "example_in": "Modifie la fonction entre backticks start_dictation",
        "example_out": "Modifie la fonction `start_dictation`.",
        "default_enabled": True,
    },
    {
        "id": "cmd_brackets",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Entre crochets",
        "triggers": ["« entre crochets … »"],
        "example_in": "Ajoute le tag entre crochets WIP",
        "example_out": "Ajoute le tag [WIP].",
        "default_enabled": True,
    },
    {
        "id": "cmd_dash_em",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Tiret cadratin (—)",
        "triggers": ["« tiret cadratin »", "« em dash »", "« m dash »"],
        "example_in": "Ce mode tiret cadratin très discret tiret cadratin est pratique",
        "example_out": "Ce mode — très discret — est pratique.",
        "default_enabled": True,
    },
    {
        "id": "cmd_colon",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Deux-points (:)",
        "triggers": ["« deux-points »"],
        "example_in": "Voici l'objectif deux-points améliorer la latence",
        "example_out": "Voici l'objectif : améliorer la latence.",
        "default_enabled": True,
    },
    {
        "id": "cmd_semicolon",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Point-virgule (;)",
        "triggers": ["« point-virgule »"],
        "example_in": "Le premier test passe point-virgule le second aussi",
        "example_out": "Le premier test passe ; le second aussi.",
        "default_enabled": True,
    },
    {
        "id": "cmd_question_mark",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Point d'interrogation (?)",
        "triggers": ["« point d'interrogation »"],
        "example_in": "Tu vois ce que je veux dire point d'interrogation",
        "example_out": "Tu vois ce que je veux dire ?",
        "default_enabled": True,
    },
    {
        "id": "cmd_exclamation_mark",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Point d'exclamation (!)",
        "triggers": ["« point d'exclamation »"],
        "example_in": "C'est nickel point d'exclamation",
        "example_out": "C'est nickel !",
        "default_enabled": True,
    },
    {
        "id": "cmd_ellipsis",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Points de suspension (…)",
        "triggers": ["« points de suspension »"],
        "example_in": "À suivre points de suspension",
        "example_out": "À suivre…",
        "default_enabled": True,
    },
    {
        "id": "cmd_keyboard_shortcuts",
        "category": "punctuation",
        "category_label": "Ponctuation, Parenthèses & Code",
        "title": "Raccourcis clavier dictés à l'oral",
        "triggers": ["« contrôle shift N »", "« contrôle C »", "« alt tab »"],
        "example_in": "Appuie sur contrôle shift c pour réécrire",
        "example_out": "Appuie sur Ctrl+Shift+C pour réécrire.",
        "default_enabled": True,
    },
    # --- Catégorie 2 : Listes à Tirets & Mise en Page ---
    {
        "id": "cmd_newline",
        "category": "formatting",
        "category_label": "Listes à Tirets & Mise en Page",
        "title": "Retour à la ligne",
        "triggers": ["« à la ligne »", "« retour à la ligne »", "« new line »"],
        "example_in": "Bonjour Camille à la ligne Je te fais le point",
        "example_out": "Bonjour Camille\nJe te fais le point.",
        "default_enabled": True,
    },
    {
        "id": "cmd_new_paragraph",
        "category": "formatting",
        "category_label": "Listes à Tirets & Mise en Page",
        "title": "Nouveau paragraphe",
        "triggers": ["« nouveau paragraphe »", "« saute une ligne »", "« new paragraph »"],
        "example_in": "Premier bloc terminé nouveau paragraphe Passons à la suite",
        "example_out": "Premier bloc terminé.\n\nPassons à la suite.",
        "default_enabled": True,
    },
    {
        "id": "cmd_bullet_list",
        "category": "formatting",
        "category_label": "Listes à Tirets & Mise en Page",
        "title": "Liste à tirets explicite",
        "triggers": ["« en liste à puces : … »", "« sous forme de tirets : … »", "« tiret X, tiret Y »"],
        "example_in": "Voici les tâches sous forme de tirets : corriger le header, ajouter le bouton, tester",
        "example_out": "Voici les tâches :\n- Corriger le header\n- Ajouter le bouton\n- Tester",
        "default_enabled": True,
    },
    {
        "id": "cmd_auto_enumeration_bullets",
        "category": "formatting",
        "category_label": "Listes à Tirets & Mise en Page",
        "title": "Détection automatique d'énumération en tirets (- )",
        "triggers": ["« Premièrement … Deuxièmement … »", "« Premier point … Deuxième point … »", "« D'abord … Ensuite … Enfin … »", "3+ éléments énumérés après « : »"],
        "example_in": "Il faut modifier trois choses : le composant Dashboard, le fichier main.py, et la base SQLite",
        "example_out": "Il faut modifier trois choses :\n- Le composant Dashboard\n- Le fichier main.py\n- La base SQLite.",
        "default_enabled": True,
    },
    # --- Catégorie 3 : Modes IA, Vision-Aware & Traduction ---
    {
        "id": "cmd_mode_architect",
        "category": "ai_modes",
        "category_label": "Modes IA, Vision-Aware & Traduction",
        "title": "Mode Prompt Architect à la voix",
        "triggers": ["« Mode Architecte : … »", "« Prompt Architect : … »", "« Mode Architecte bug fix : … »", "« Mode Architecte checklist : … »"],
        "example_in": "Mode Architecte bug fix : le bouton dans Dashboard.tsx ne rafraîchit pas l'état",
        "example_out": "### Symptôme & Bug observé\n...\n### Correctif & Comportement attendu\n- ...",
        "default_enabled": True,
    },
    {
        "id": "cmd_mode_vision_aware",
        "category": "ai_modes",
        "category_label": "Modes IA, Vision-Aware & Traduction",
        "title": "Mode Vision-Aware à la voix (Analyse du rectangle sélectionné)",
        "triggers": ["« Vision Aware : … »", "« Sur cette zone : … »", "« Regarde ce rectangle : … »"],
        "example_in": "Vision Aware : corrige l'alignement du composant sélectionné dans ce rectangle",
        "example_out": "Prompt Architect généré avec l'analyse visuelle + OCR du rectangle sélectionné",
        "default_enabled": True,
    },
    {
        "id": "cmd_translate_en",
        "category": "ai_modes",
        "category_label": "Modes IA, Vision-Aware & Traduction",
        "title": "Traduction instantanée en Anglais",
        "triggers": ["« En anglais : … »", "« Traduis en anglais : … »", "« In English: … »"],
        "example_in": "En anglais : Peux-tu vérifier le déploiement sur le serveur ?",
        "example_out": "Could you check the deployment on the server?",
        "default_enabled": True,
    },
    {
        "id": "cmd_translate_es",
        "category": "ai_modes",
        "category_label": "Modes IA, Vision-Aware & Traduction",
        "title": "Traduction instantanée en Espagnol",
        "triggers": ["« En espagnol : … »", "« Traduis en espagnol : … »"],
        "example_in": "En espagnol : Bonjour à tous, on commence la réunion",
        "example_out": "Hola a todos, empezamos la reunión.",
        "default_enabled": True,
    },
    {
        "id": "cmd_translate_de",
        "category": "ai_modes",
        "category_label": "Modes IA, Vision-Aware & Traduction",
        "title": "Traduction instantanée en Allemand",
        "triggers": ["« En allemand : … »", "« Traduis en allemand : … »"],
        "example_in": "En allemand : Le projet avance très bien",
        "example_out": "Das Projekt kommt sehr gut voran.",
        "default_enabled": True,
    },
    {
        "id": "cmd_translate_it_pt_ja",
        "category": "ai_modes",
        "category_label": "Modes IA, Vision-Aware & Traduction",
        "title": "Traduction instantanée en Italien / Portugais / Japonais",
        "triggers": ["« En italien : … »", "« En portugais : … »", "« En japonais : … »"],
        "example_in": "En italien : Merci beaucoup pour ton retour",
        "example_out": "Grazie mille per il tuo feedback.",
        "default_enabled": True,
    },
    {
        "id": "cmd_translate_fr",
        "category": "ai_modes",
        "category_label": "Modes IA, Vision-Aware & Traduction",
        "title": "Traduction instantanée en Français",
        "triggers": ["« En français : … »", "« Traduis en français : … »"],
        "example_in": "En français : We need to refactor the authentication flow",
        "example_out": "Nous devons refactoriser le flux d'authentification.",
        "default_enabled": True,
    },
    # --- Catégorie 4 : Actions Rapides & Macros Vocales ---
    {
        "id": "cmd_create_note",
        "category": "quick_actions",
        "category_label": "Actions Rapides & Macros Vocales",
        "title": "Créer une Note vocale à la volée",
        "triggers": ["« Crée une note : … »", "« Nouvelle note : … »", "« Note vocale : … »"],
        "example_in": "Crée une note : Penser à tester le mode Vision-Aware sur Uppwind demain",
        "example_out": "Crée automatiquement une note dans l'onglet Notes + copie le texte",
        "default_enabled": True,
    },
    {
        "id": "cmd_add_dictionary",
        "category": "quick_actions",
        "category_label": "Actions Rapides & Macros Vocales",
        "title": "Ajouter un mot au Dictionnaire par la voix",
        "triggers": ["« Ajoute au dictionnaire : [mot] »", "« Ajoute au dictionnaire : [mot] remplace [cible] »"],
        "example_in": "Ajoute au dictionnaire : Pogosphere",
        "example_out": "Ajoute « Pogosphere » dans ton Dictionnaire personnel",
        "default_enabled": True,
    },
    {
        "id": "cmd_search_google",
        "category": "quick_actions",
        "category_label": "Actions Rapides & Macros Vocales",
        "title": "Recherche Google vocale directe",
        "triggers": ["« Recherche Google : … »", "« Cherche sur Google : … »"],
        "example_in": "Recherche Google : WebAudio API AudioWorklet latency",
        "example_out": "Ouvre directement la recherche Google dans ton navigateur",
        "default_enabled": True,
    },
    {
        "id": "cmd_search_perplexity",
        "category": "quick_actions",
        "category_label": "Actions Rapides & Macros Vocales",
        "title": "Recherche Perplexity / IA directe",
        "triggers": ["« Recherche Perplexity : … »", "« Cherche sur Perplexity : … »"],
        "example_in": "Recherche Perplexity : Electron BrowserWindow setIgnoreMouseEvents Windows",
        "example_out": "Ouvre directement la recherche sur Perplexity.ai",
        "default_enabled": True,
    },
    {
        "id": "cmd_context_basket",
        "category": "quick_actions",
        "category_label": "Actions Rapides & Macros Vocales",
        "title": "Ajouter au Panier de Contexte Multi-Blocs (Alt+Shift+!)",
        "triggers": ["« Ajoute au panier »", "« Ajoute au contexte »", "« Mets dans le panier »"],
        "example_in": "Ajoute au panier : ce bloc de code dans Dashboard.tsx",
        "example_out": "Ajoute la sélection actuelle (ou la note) au Panier de Contexte pour Prompt Architect",
        "default_enabled": True,
    },
    {
        "id": "cmd_conf_bookmark",
        "category": "quick_actions",
        "category_label": "Actions Rapides & Macros Vocales",
        "title": "Signet Vocal / Temps Fort en Conférence (⭐)",
        "triggers": ["« Marque ce moment »", "« Temps fort »", "« Signet vocal : … »"],
        "example_in": "Marque ce moment : décision sur l'architecture WebSocket",
        "example_out": "Ajoute un signet horodaté ⭐ Temps Fort dans la conférence en cours",
        "default_enabled": True,
    },
]


def is_voice_command_enabled(cmd_id: str, voice_commands_config: Optional[Dict[str, bool]] = None) -> bool:
    if not voice_commands_config:
        return True
    return bool(voice_commands_config.get(cmd_id, True))


VISION_AWARE_VOICE_TRIGGER_RE = re.compile(
    r"^\s*(?:en\s+mode\s+)?(?:vision\s*[- ]?aware|sur\s+cette\s+zone|dans\s+ce\s+rectangle|regarde\s+ce\s+rectangle|analyse\s+cette\s+zone)\s*[,:\-–]?\s*",
    flags=re.IGNORECASE,
)

QUICK_ACTION_NOTE_RE = re.compile(
    r"^\s*(?:cr[ée]e\s+une\s+note|cr[ée]er\s+une\s+note|nouvelle\s+note|note\s+vocale)\s*[,:\-–]?\s+(?P<body>.+)$",
    flags=re.IGNORECASE | re.DOTALL,
)
QUICK_ACTION_DICT_RE = re.compile(
    r"^\s*(?:ajoute|ajouter)\s+au\s+dictionnaire\s*[,:\-–]?\s+(?P<body>.+)$",
    flags=re.IGNORECASE,
)
QUICK_ACTION_GOOGLE_RE = re.compile(
    r"^\s*(?:recherche\s+google|cherche\s+sur\s+google)\s*[,:\-–]?\s+(?P<query>.+)$",
    flags=re.IGNORECASE,
)
QUICK_ACTION_PERPLEXITY_RE = re.compile(
    r"^\s*(?:recherche\s+perplexity|cherche\s+sur\s+perplexity)\s*[,:\-–]?\s+(?P<query>.+)$",
    flags=re.IGNORECASE,
)
QUICK_ACTION_CONTEXT_BASKET_RE = re.compile(
    r"^\s*(?:ajoute(?:\s+ça)?\s+au\s+(?:panier|contexte)|mets(?:\s+ça)?\s+dans\s+le\s+panier)(?:\s*[,:\-–]?\s*(?P<note>.*))?$",
    flags=re.IGNORECASE | re.DOTALL,
)
QUICK_ACTION_CONF_BOOKMARK_RE = re.compile(
    r"^\s*(?:marque\s+ce\s+moment|temps\s+fort|signet(?:\s+vocal)?|note\s+ce\s+moment)(?:\s*[,:\-–]?\s*(?P<note>.*))?$",
    flags=re.IGNORECASE | re.DOTALL,
)


def detect_quick_action_voice_command(
    text: str,
    voice_commands_config: Optional[Dict[str, bool]] = None,
) -> Tuple[Optional[str], Optional[str]]:
    """
    Detects spoken Quick Action voice commands (`Crée une note ...`, `Ajoute au dictionnaire ...`,
    `Recherche Google ...`, `Recherche Perplexity ...`, `Ajoute au panier ...`, `Marque ce moment ...`, or `Vision Aware ...`).
    Returns `(action_name, argument_text)` or `(None, None)`.
    """
    cleaned = (text or "").strip()
    if not cleaned:
        return None, None

    if is_voice_command_enabled("cmd_create_note", voice_commands_config):
        m = QUICK_ACTION_NOTE_RE.match(cleaned)
        if m and m.group("body").strip():
            return "create_note", m.group("body").strip().rstrip(".")

    if is_voice_command_enabled("cmd_add_dictionary", voice_commands_config):
        m = QUICK_ACTION_DICT_RE.match(cleaned)
        if m and m.group("body").strip():
            body = m.group("body").strip().rstrip(".")
            return "add_dictionary", body

    if is_voice_command_enabled("cmd_search_google", voice_commands_config):
        m = QUICK_ACTION_GOOGLE_RE.match(cleaned)
        if m and m.group("query").strip():
            return "search_google", m.group("query").strip().rstrip(".")

    if is_voice_command_enabled("cmd_search_perplexity", voice_commands_config):
        m = QUICK_ACTION_PERPLEXITY_RE.match(cleaned)
        if m and m.group("query").strip():
            return "search_perplexity", m.group("query").strip().rstrip(".")

    if is_voice_command_enabled("cmd_context_basket", voice_commands_config):
        m = QUICK_ACTION_CONTEXT_BASKET_RE.match(cleaned)
        if m:
            note = (m.group("note") or "").strip().rstrip(".")
            return "context_basket", note

    if is_voice_command_enabled("cmd_conf_bookmark", voice_commands_config):
        m = QUICK_ACTION_CONF_BOOKMARK_RE.match(cleaned)
        if m:
            note = (m.group("note") or "").strip().rstrip(".")
            return "conference_bookmark", note

    if is_voice_command_enabled("cmd_mode_vision_aware", voice_commands_config):
        m = VISION_AWARE_VOICE_TRIGGER_RE.match(cleaned)
        if m:
            rest = cleaned[m.end():].strip()
            if rest:
                return "vision_aware", rest

    return None, None


def build_vision_prompt_architect_prompts(
    raw_dictation: str,
    ocr_text: str,
    bounds: Dict[str, Any],
    target_ide: str = "antigravity",
    format_style: str = "structured",
    workspace_context: Optional[List[str]] = None,
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    win_info: Optional[Dict[str, Any]] = None,
) -> Tuple[str, str]:
    """
    Builds System + User prompts for Vision-Aware Prompt Architect: combines the user's oral
    dictation with the visual/OCR content of the screen rectangle selected via Alt+!.
    """
    base_sys, _ = build_prompt_architect_prompts(
        raw_dictation=raw_dictation,
        target_ide=target_ide,
        format_style=format_style,
        workspace_context=workspace_context,
        dictionary_items=dictionary_items,
    )
    w_info = win_info or {}
    app_name = w_info.get("app_name") or "Windows"
    win_title = w_info.get("window_title") or ""
    rect_desc = f"Zone d'écran sélectionnée (Vision-Aware) : x={bounds.get('x', 0)}, y={bounds.get('y', 0)}, {bounds.get('width', 0)}×{bounds.get('height', 0)} px dans {app_name} ({win_title})"

    vision_sys = (
        base_sys
        + "\n\nMODE VISION-AWARE ACTIF :\n"
        "L'utilisateur a sélectionné un rectangle précis sur son écran (via Alt+!) tout en dictant sa consigne à l'oral.\n"
        "- Exploite à la fois la transcription vocale (`<oral_dictation>`) ET le contenu visuel / texte OCR extrait du rectangle sélectionné (`<selected_screen_region>`) pour produire un prompt IDE ultra-précis.\n"
        "- Cite explicitement dans le prompt généré les éléments visuels, messages d'erreur, noms de fichiers, composants ou textes présents dans le rectangle sélectionné afin que l'agent de code sache exactement sur quoi intervenir."
    )

    ocr_section = ocr_text.strip() if ocr_text and ocr_text.strip() else "(Image capturée — analyser le contenu visuel de la zone sélectionnée)"
    user_prompt = (
        f"<selected_screen_region>\n"
        f"{rect_desc}\n"
        f"Texte / Code / UI détecté dans le rectangle sélectionné :\n"
        f"{ocr_section}\n"
        f"</selected_screen_region>\n\n"
        f"<oral_dictation>\n{raw_dictation.strip()}\n</oral_dictation>\n\n"
        f"Restructure cette dictée Vision-Aware et le contenu du rectangle sélectionné en un prompt IDE chirurgical prêt à coller :"
    )
    return vision_sys, user_prompt


SPOKEN_SELECTION_INSTRUCTION_RE = re.compile(
    r"^\s*(?:"
    r"reformule(?:\s+ça|\s+ce\s+texte|\s+cette\s+phrase)?|"
    r"r[ée][ée]cris(?:\s+ça|\s+ce\s+texte|\s+cette\s+fonction|\s+cette\s+phrase)?|"
    r"corrige(?:\s+les\s+fautes|\s+l'orthographe|\s+ça|\s+ce\s+texte)?|"
    r"transforme(?:\s+ça|\s+ce\s+texte|\s+cette\s+liste|\s+cette\s+s[ée]lection)?\s+en|"
    r"convertis(?:\s+ça|\s+ce\s+texte)?\s+en|"
    r"mets(?:\s+ça|\s+ce\s+texte)?\s+(?:en|sous\s+forme\s+de|entre)|"
    r"r[ée]sume(?:\s+ça|\s+ce\s+texte|\s+ce\s+paragraphe)?|"
    r"simplifie(?:\s+ça|\s+ce\s+texte)?|"
    r"raccourcis(?:\s+ça|\s+ce\s+texte)?|"
    r"d[ée]veloppe(?:\s+ça|\s+ce\s+point)?|"
    r"rends(?:\s+ça|\s+ce\s+texte|\s+ce\s+message)?\s+plus|"
    r"am[ée]liore(?:\s+ça|\s+ce\s+texte|\s+le\s+style)?|"
    r"refactorise(?:\s+ça|\s+ce\s+code|\s+cette\s+fonction)?|"
    r"traduis\s+(?:ça|ce\s+texte|cette\s+s[ée]lection)\s+en|"
    r"en\s+(?:tableau\s+markdown|liste\s+à\s+puces|liste\s+à\s+tirets|majuscules|minuscules|bloc\s+de\s+code|json)"
    r")\b",
    flags=re.IGNORECASE,
)


def is_spoken_selection_instruction(spoken_text: str) -> bool:
    """
    Returns True if `spoken_text` is an editing/transformation instruction meant to operate
    in-place on the currently highlighted text selection.
    """
    if not spoken_text or not spoken_text.strip():
        return False
    return bool(SPOKEN_SELECTION_INSTRUCTION_RE.search(spoken_text.strip()))


def apply_selection_instruction_fallback(
    selected_text: str,
    instruction: str,
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
) -> str:
    """
    Deterministic fallback for Mode Sélection + Exécution Vocale In-Place (`Alt+:`) when offline.
    Applies common structural, casing, list, table, code, and conciseness transformations directly
    to `selected_text`.
    """
    src = (selected_text or "").strip()
    if not src:
        return instruction.strip()
    inst_low = (instruction or "").lower().strip()

    if "majuscule" in inst_low or "uppercase" in inst_low:
        return src.upper()
    if "minuscule" in inst_low or "lowercase" in inst_low:
        return src.lower()
    if "backtick" in inst_low or "code inline" in inst_low:
        return f"`{src.strip('`')}`"
    if "bloc de code" in inst_low or "code block" in inst_low:
        return f"```\n{src}\n```"
    if "parenthèse" in inst_low:
        return f"({src.strip('()')})"
    if "guillemet" in inst_low:
        return f"« {src.strip('«»\" ')} »"

    if "tableau" in inst_low or "table" in inst_low:
        lines = [ln.strip(" -•*\t") for ln in re.split(r"[\r\n]+|;\s*", src) if ln.strip()]
        if len(lines) == 1 and "," in lines[0]:
            lines = [it.strip() for it in lines[0].split(",") if it.strip()]
        rows = ["| Élément | Détail / Statut |", "| :--- | :--- |"]
        for idx, ln in enumerate(lines, 1):
            if ":" in ln:
                k, v = ln.split(":", 1)
                rows.append(f"| **{k.strip()}** | {v.strip()} |")
            else:
                rows.append(f"| #{idx} | {ln} |")
        return "\n".join(rows)

    if any(k in inst_low for k in ("liste", "tiret", "puce", "bullet")):
        parts = [
            p.strip(" -•*\t.")
            for p in re.split(r"[\r\n]+|;\s*|(?<=[\.\!\?])\s+|,\s+(?:et\s+)?", src)
            if p.strip(" -•*\t.")
        ]
        if len(parts) >= 2:
            return "\n".join(f"- {p[0].upper() + p[1:]}" for p in parts)
        return f"- {src[0].upper() + src[1:]}"

    if any(k in inst_low for k in ("numérot", "numbered", "étape")):
        parts = [
            p.strip(" -•*\t.")
            for p in re.split(r"[\r\n]+|;\s*|(?<=[\.\!\?])\s+|,\s+(?:et\s+)?", src)
            if p.strip(" -•*\t.")
        ]
        if len(parts) >= 2:
            return "\n".join(f"{i}. {p[0].upper() + p[1:]}" for i, p in enumerate(parts, 1))
        return f"1. {src[0].upper() + src[1:]}"

    # Default: clean & polish the selected text (or concise version)
    cleaned, _ = apply_deterministic_rules(src, dictionary_items or [], [])
    if any(k in inst_low for k in ("concis", "court", "raccourci", "résume", "direct")):
        return build_quick_rephrase_fallback(cleaned or src, variation_index=2, dictionary_items=dictionary_items)
    return build_quick_rephrase_fallback(cleaned or src, variation_index=1, dictionary_items=dictionary_items)


REPHRASE_VARIATION_STYLES: List[Dict[str, str]] = [
    {
        "id": "natural_fluid",
        "label": "Variante #1 — Clair, Fluide & Naturel",
        "short_label": "Fluide & Naturel",
        "instructions": (
            "Reformule ce texte de manière fluide, claire et naturelle, en corrigeant les éventuelles lourdeurs "
            "ou maladresses tout en conservant exactement le ton et le sens d'origine."
        ),
    },
    {
        "id": "concise_punchy",
        "label": "Variante #2 — Concis, Direct & Percutant",
        "short_label": "Concis & Percutant",
        "instructions": (
            "Reformule ce texte dans une version plus concise, directe et percutante. "
            "Élimine tous les mots superflus et va droit au but sans perdre aucune information clé."
        ),
    },
    {
        "id": "pro_structured",
        "label": "Variante #3 — Ton Professionnel & Soigné",
        "short_label": "Pro & Soigné",
        "instructions": (
            "Reformule ce texte avec un vocabulaire précis, structuré et particulièrement soigné, "
            "idéal pour une communication professionnelle, technique ou officielle."
        ),
    },
    {
        "id": "alternative_syntax",
        "label": "Variante #4 — Tournure Alternative & Dynamique",
        "short_label": "Tournure Alternative",
        "instructions": (
            "Change complètement la construction grammaticale et l'ordre d'attaque de la phrase pour proposer "
            "une tournure fraîche, dynamique et différente des précédentes, tout en gardant 100% du sens."
        ),
    },
    {
        "id": "actionable_structured",
        "label": "Variante #5 — Synthétique / Structurée",
        "short_label": "Synthétique",
        "instructions": (
            "Propose une reformulation synthétique et cristalline (avec tirets `- ` si le texte contient plusieurs idées, "
            "ou en une phrase d'impact s'il est court), totalement distincte des formulations précédentes."
        ),
    },
]


def build_quick_rephrase_prompts(
    original_text: str,
    variation_index: int = 1,
    previous_variants: Optional[List[str]] = None,
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    win_info: Optional[Dict[str, Any]] = None,
) -> Tuple[str, str, str]:
    """
    Builds System Prompt, User Prompt, and Variation Label for the `Alt+;` Instant Selection Rephrase shortcut.
    Each successive press of `Alt+;` increments `variation_index` (1, 2, 3, 4, 5...) and passes all
    `previous_variants` so the LLM guarantees a brand-new formulation every single time.
    """
    idx = max(1, int(variation_index or 1))
    style_entry = REPHRASE_VARIATION_STYLES[(idx - 1) % len(REPHRASE_VARIATION_STYLES)]
    var_label = (
        style_entry["label"]
        if idx <= len(REPHRASE_VARIATION_STYLES)
        else f"Variante #{idx} — {style_entry['short_label']}"
    )

    vocab_terms: List[str] = []
    if dictionary_items:
        for d in dictionary_items:
            if d.get("is_active", 1):
                w = (d.get("replacement") or d.get("word") or "").strip()
                if w and w not in vocab_terms:
                    vocab_terms.append(w)

    w_info = win_info or {}
    app_name = w_info.get("app_name") or "Windows"
    prev_list = [v.strip() for v in (previous_variants or []) if v and v.strip()]
    avoid_block = ""
    if prev_list:
        formatted_prev = "\n".join(f"- {v}" for v in prev_list[-6:])
        avoid_block = (
            f"\n\nVARIANTES DÉJÀ PROPOSÉES (INTERDICTION ABSOLUE DE LES RÉPÉTER — PROPOSE UNE FORMULATION DIFFÉRENTE) :\n"
            f"{formatted_prev}\n"
        )

    sys_prompt = f"""Tu es le moteur de **Reformulation Instantanée (`Alt+;`)** de Kaona Speech.
L'utilisateur a surligné un passage de texte dans "{app_name}" et appuyé sur son raccourci de reformulation (Appui #{idx} : **{var_label}**).

DIRECTIVE DE STYLE POUR CET APPUI (#{idx}) :
{style_entry['instructions']}

RÈGLES STRICTES :
1. Conserve 100% du sens, de la langue d'origine (français, anglais ou franglais technique) et des termes techniques / noms propres ({', '.join(vocab_terms[:40]) or 'Kaona Speech, Uppwind, Antigravity'}).
2. Produis une formulation **nettement différente** du texte original et de toutes les variantes déjà proposées.{avoid_block}
3. Renvoie UNIQUEMENT le texte reformulé prêt à remplacer la sélection (aucun guillemet englobant, aucun préambule, aucune explication)."""

    user_prompt = (
        f"<selected_text>\n{original_text.strip()}\n</selected_text>\n\n"
        f"Propose la **{var_label}** (différente de l'original et des variantes précédentes) :"
    )
    return sys_prompt, user_prompt, var_label


def build_quick_rephrase_fallback(
    original_text: str,
    variation_index: int = 1,
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
) -> str:
    """
    Deterministic multi-variant rephraser when offline (no Cloud API key / Ollama unreachable).
    Produces distinct variations on each press of `Alt+;` (#1 Fluide, #2 Concis, #3 Structuré, #4 Alternatif).
    """
    cleaned, _ = apply_deterministic_rules(original_text.strip(), dictionary_items or [], [])
    base = (cleaned or original_text).strip()
    if not base:
        return original_text

    slot = ((max(1, variation_index) - 1) % 4) + 1

    if slot == 1:
        # Variant 1: Smooth conversational connectors -> clean polished prose
        v1 = re.sub(r"\b(?:en\s+fait|du\s+coup|genre|bon\s+bah|écoute)\b\s*,?\s*", "", base, flags=re.IGNORECASE)
        v1 = re.sub(r"\bje\s+pense\s+qu'il\s+faudrait\s+qu'on\b", "Il faudrait que l'on", v1, flags=re.IGNORECASE)
        v1 = re.sub(r"\bce\s+serait\s+bien\s+de\s+faire\s+en\s+sorte\s+que\b", "Assurons-nous que", v1, flags=re.IGNORECASE)
        v1 = re.sub(r"\bce\s+serait\s+bien\s+qu'on\s+puisse\b", "Nous devrions pouvoir", v1, flags=re.IGNORECASE)
        v1 = re.sub(r"\s{2,}", " ", v1).strip()
        if v1 and v1[0].islower():
            v1 = v1[0].upper() + v1[1:]
        if v1 == base:
            v1 = re.sub(r"\bil\s+faut\b", "il convient de", v1, flags=re.IGNORECASE)
            if v1 == base and not v1.endswith("!"):
                v1 = v1.rstrip(".") + " — version révisée." if len(v1) < 12 else v1
        return v1

    if slot == 2:
        # Variant 2: Concise & Direct (strip introductory hedging)
        v2 = re.sub(
            r"^(?:Je\s+pense\s+que\s+|Il\s+me\s+semble\s+que\s+|J'ai\s+l'impression\s+que\s+|"
            r"Ce\s+serait\s+(?:vraiment\s+)?(?:bien|cool|top)\s+(?:si\s+on\s+pouvait\s+|de\s+|qu'on\s+puisse\s+)|"
            r"Il\s+faudrait\s+(?:peut-être\s+)?(?:qu'on\s+|que\s+tu\s+)?)",
            "",
            base,
            flags=re.IGNORECASE,
        ).strip()
        v2 = re.sub(r"\b(?:vraiment|un\s+petit\s+peu|un\s+peu|potentiellement|éventuellement)\b\s*", "", v2, flags=re.IGNORECASE)
        v2 = re.sub(r"\s{2,}", " ", v2).strip()
        if v2 and v2[0].islower():
            v2 = v2[0].upper() + v2[1:]
        return v2 or base

    if slot == 3:
        # Variant 3: Structured / Bulleted if multi-clause, or formal framing
        clauses = [c.strip() for c in re.split(r"(?<=[\.\!\?;])\s+|,\s+(?:et\s+|mais\s+|puis\s+|ainsi\s+que\s+)", base) if c.strip()]
        if len(clauses) >= 2:
            bullets = []
            for c in clauses:
                c_clean = c.rstrip(".")
                if c_clean:
                    bullets.append(f"- {c_clean[0].upper() + c_clean[1:]}")
            return "\n".join(bullets)
        return f"Objectif : {base[0].lower() + base[1:]}" if len(base) > 3 else base

    # Variant 4: Alternative dynamic phrasing
    v4 = re.sub(r"^On\s+doit\s+", "L'objectif est de ", base, flags=re.IGNORECASE)
    if v4 == base:
        v4 = re.sub(r"^Il\s+faut\s+", "Priorité : ", base, flags=re.IGNORECASE)
    if v4 == base:
        v4 = f"En résumé : {base[0].lower() + base[1:]}" if len(base) > 4 else base
    return v4


SPOKEN_SELECTION_QUESTION_RE = re.compile(
    r"^\s*(?:"
    r"explique(?:-moi)?(?:\s+ça|\s+ce\s+code|\s+cette\s+erreur|\s+ce\s+texte|\s+cette\s+fonction|\s+pourquoi)?|"
    r"qu['’]est-ce\s+que\s+(?:ça\s+veut\s+dire|c['’]est|fait\s+ce|fait\s+cette|ça\s+fait)|"
    r"ça\s+veut\s+dire\s+quoi|"
    r"c['’]est\s+quoi\s+(?:ça|ce\s+code|cette\s+erreur|cette\s+fonction|ce\s+message|ce\s+terme)|"
    r"pourquoi\s+(?:ça\s+crash|ça\s+plante|j['’]ai\s+cette\s+erreur|ça\s+ne\s+marche\s+pas|il\s+y\s+a)|"
    r"que\s+signifie|"
    r"analyse(?:-moi)?\s+(?:cette\s+erreur|ce\s+bug|ce\s+log|ce\s+code)|"
    r"dis-moi\s+(?:ce\s+que|pourquoi|comment)|"
    r"what\s+does\s+this\s+mean|"
    r"explain\s+this"
    r")\b",
    flags=re.IGNORECASE,
)


def is_spoken_selection_question(spoken_text: str) -> bool:
    """
    Returns True if `spoken_text` is a question or explanation request about the currently
    selected text/code/error (Feature #3: Mode Sélection + Question Flash without overwriting the selection).
    """
    if not spoken_text or not spoken_text.strip():
        return False
    clean = spoken_text.strip()
    if is_spoken_selection_instruction(clean):
        return False
    if SPOKEN_SELECTION_QUESTION_RE.search(clean):
        return True
    if clean.endswith("?") and any(
        w in clean.lower()
        for w in ("pourquoi", "comment", "qu'est-ce", "c'est quoi", "veut dire", "signifie", "explique", "erreur")
    ):
        return True
    return False


def build_selection_question_prompts(
    selected_text: str,
    question: str,
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    win_info: Optional[Dict[str, Any]] = None,
) -> Tuple[str, str]:
    """
    Builds System + User prompts for Feature #3: Mode Sélection + Question Flash (Explain / Ask In-Place).
    Answers the user's spoken question about the highlighted text/code/log concisely without overwriting their editor.
    """
    w_info = win_info or {}
    app_name = w_info.get("app_name") or "Windows"
    win_title = w_info.get("window_title") or ""
    vocab_terms: List[str] = []
    if dictionary_items:
        for d in dictionary_items:
            if d.get("is_active", 1):
                w = (d.get("replacement") or d.get("word") or "").strip()
                if w and w not in vocab_terms:
                    vocab_terms.append(w)

    sys_prompt = f"""Tu es l'assistant **Sélection + Question Flash** de Kaona Speech.
L'utilisateur a surligné un extrait de texte, de code ou un message d'erreur dans "{app_name}" ({win_title}) et pose une question à voix haute à son sujet (sans vouloir écraser sa sélection).

RÈGLES STRICTES :
1. Réponds de manière **ultra-claire, directe, synthétique et immédiatement utile** (2 à 5 phrases ou une courte liste à tirets `- `).
2. Si la sélection est une erreur ou du code, explique la cause exacte en une phrase puis indique la piste de correction concrète.
3. Si la sélection est un texte ou un terme dans une langue étrangère, explique-le ou traduis-le clairement en français.
4. Conserve les termes techniques et noms de projets ({', '.join(vocab_terms[:30]) or 'Kaona Speech, Uppwind, Antigravity'})."""

    user_prompt = (
        f"<selected_text>\n{selected_text.strip()}\n</selected_text>\n\n"
        f"<spoken_question>\n{question.strip()}\n</spoken_question>\n\n"
        f"Réponse synthétique et directe :"
    )
    return sys_prompt, user_prompt


def build_selection_question_fallback(selected_text: str, question: str) -> str:
    """
    Deterministic offline fallback for Mode Sélection + Question Flash when no LLM is reachable.
    Analyzes error traces, code snippets, or text selections locally.
    """
    src = (selected_text or "").strip()
    q = (question or "").strip()
    if not src:
        return "Aucun texte sélectionné à analyser."
    lines = [ln.strip() for ln in src.splitlines() if ln.strip()]
    word_count = len(src.split())
    char_count = len(src)

    # Check common error patterns
    err_match = re.search(
        r"\b(TypeError|ReferenceError|SyntaxError|ValueError|KeyError|AttributeError|ImportError|RuntimeError|NullPointerException|Exception|Error)\b[:\s]*([^\n]{0,140})",
        src,
        flags=re.IGNORECASE,
    )
    if err_match:
        err_type = err_match.group(1)
        err_msg = err_match.group(2).strip()
        return (
            f"⚡ **Diagnostic rapide ({err_type})** : `{err_msg or err_type}`\n"
            f"- **Sélection analysée** : {len(lines)} ligne(s), {word_count} mots.\n"
            f"- **Action suggérée** : Clique sur **« ⚡ Ouvrir dans Prompt Architect »** ci-dessous pour générer un prompt de correctif chirurgical prêt à coller dans Antigravity / Claude Code."
        )

    return (
        f"💡 **Analyse de la sélection** ({len(lines)} ligne(s), {word_count} mots, {char_count} caractères) :\n"
        f"- **Question posée** : « {q} »\n"
        f"- **Extrait** : `{src[:140]}{'…' if len(src) > 140 else ''}`\n"
        f"- *Astuce : clique sur **⚡ Ouvrir dans Prompt Architect** pour transformer cette sélection et ta question en prompt IDE complet.*"
    )


def parse_email_metadata(raw_email: str, win_info: Optional[Dict[str, Any]] = None) -> Dict[str, str]:
    """
    Extracts sender name, sender email, subject line, mail client name, and language ('fr' or 'en')
    from a selected email body and/or active window title (Gmail, Outlook, ProtonMail, Thunderbird, Spark, etc.).
    """
    text = (raw_email or "").strip()
    w_info = win_info or {}
    win_title = (w_info.get("window_title") or "").strip()
    app_name = (w_info.get("app_name") or "Messagerie").strip()

    sender_name = ""
    sender_email = ""
    subject = ""

    # 1. Try explicit headers in the selected text ("De : ...", "From: ...", "Objet : ...", "Subject: ...")
    m_from = re.search(
        r"(?:^|\n)\s*(?:De|From|Expéditeur)\s*:\s*([^\n<]{2,60}?)(?:\s*<([^>\n]+@[^>\n]+)>)?\s*(?:\n|$)",
        text,
        flags=re.IGNORECASE,
    )
    if m_from:
        sender_name = m_from.group(1).strip(" \"'")
        if m_from.group(2):
            sender_email = m_from.group(2).strip()

    if not sender_email:
        m_addr = re.search(r"([a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+)", text[:600])
        if m_addr:
            sender_email = m_addr.group(1)

    m_subj = re.search(
        r"(?:^|\n)\s*(?:Objet|Subject|Sujet)\s*:\s*([^\n]{2,120})",
        text,
        flags=re.IGNORECASE,
    )
    if m_subj:
        subject = m_subj.group(1).strip()

    # 2. Try extracting sender name from closing signature of the received email ("Cordialement,\nJean Dupont")
    if not sender_name:
        m_sig = re.search(
            r"(?:Cordialement|Bien\s+à\s+vous|Bien\s+cordialement|Merci(?:\s+d'avance)?|Best\s+regards|Kind\s+regards|Thanks|Cheers|À\s+bientôt)\s*,?\s*\n+\s*([A-ZÀ-Ý][a-zà-ÿ]+(?:\s+[A-ZÀ-Ý][a-zà-ÿ]+){0,2})",
            text,
            flags=re.IGNORECASE,
        )
        if m_sig:
            cand = m_sig.group(1).strip()
            if cand:
                sender_name = cand

    # 3. Try extracting subject from Gmail / Outlook / Thunderbird window title
    if not subject and win_title:
        clean_t = re.sub(
            r"\s*[-–—|]\s*(?:Gmail|Outlook|Courrier|Mail|Thunderbird|Proton\s*Mail|Spark|Google\s*Chrome|Brave|Mozilla\s*Firefox|Microsoft\s*Edge).*$",
            "",
            win_title,
            flags=re.IGNORECASE,
        ).strip()
        clean_t = re.sub(r"\s*[-–—]\s*[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+.*$", "", clean_t).strip()
        if clean_t and len(clean_t) >= 3 and clean_t.lower() not in ("kaona speech", "nouvel onglet", "inbox", "boîte de réception"):
            subject = clean_t[:110]

    lang = detect_segment_language(text) if text else "fr"
    return {
        "sender_name": sender_name,
        "sender_email": sender_email,
        "subject": subject,
        "mail_app": app_name,
        "window_title": win_title,
        "detected_lang": lang,
    }


def build_email_reply_prompts(
    email_text: str,
    user_instructions: str = "",
    tone: str = "professional",
    reply_intent: str = "auto",
    sender_name: str = "",
    subject: str = "",
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    win_info: Optional[Dict[str, Any]] = None,
) -> Tuple[str, str]:
    """
    Builds System + User prompts for the Smart Email Reply tool (`Alt+M` / Sidebar Email Studio).
    """
    meta = parse_email_metadata(email_text, win_info)
    eff_sender = sender_name or meta["sender_name"] or "l'expéditeur"
    eff_subject = subject or meta["subject"] or ""
    lang = meta["detected_lang"]

    tone_desc = {
        "professional": "Professionnel, courtois, clair et fluide",
        "friendly": "Cordial, chaleureux, naturel et accessible",
        "concise": "Concis, direct et efficace (va droit à l'essentiel en quelques phrases)",
        "formal": "Formel, soigné et institutionnel (vouvoiement irréprochable)",
        "english": "En anglais professionnel et idiomatique (Professional & natural English)",
    }.get(tone, "Professionnel, courtois et naturel")

    intent_desc = {
        "auto": "Réponds de manière pertinente à tous les points ou questions de l'e-mail reçu.",
        "accept": "Accepte / confirme positivement la proposition ou demande contenue dans l'e-mail.",
        "schedule": "Propose de convenir d'un créneau d'appel ou de rendez-vous et confirme ta disponibilité.",
        "clarify": "Remercie pour le message et demande poliment quelques précisions complémentaires avant de valider.",
        "decline": "Décline poliment et avec tact la proposition tout en laissant la porte ouverte pour la suite.",
        "acknowledge": "Accuse réception avec remerciements et indique que tu reviens vers l'expéditeur très vite.",
    }.get(reply_intent, "Réponds de manière pertinente à l'e-mail reçu.")

    vocab_terms: List[str] = []
    if dictionary_items:
        for d in dictionary_items:
            if d.get("is_active", 1):
                w = (d.get("replacement") or d.get("word") or "").strip()
                if w and w not in vocab_terms:
                    vocab_terms.append(w)

    sys_prompt = f"""Tu es l'assistant **Réponse E-mail Intelligente** de Kaona Speech.
L'utilisateur a sélectionné un e-mail ouvert dans son navigateur ou son application mail et souhaite générer une réponse impeccable prête à envoyer.

PARAMÈTRES DE LA RÉPONSE :
- **Expéditeur détecté** : {eff_sender}
- **Objet du mail** : {eff_subject or "(Non spécifié)"}
- **Ton souhaité** : {tone_desc}
- **Orientation / Intention** : {intent_desc}
- **Langue** : {"Anglais (English)" if tone == "english" else ("Même langue que l'e-mail reçu (" + ("Anglais" if lang == "en" else "Français") + ")")}

RÈGLES STRICTES :
1. Rédige UNIQUEMENT le corps de l'e-mail de réponse prêt à être collé dans le champ de réponse (avec formule d'appel adaptée, paragraphes aérés et formule de salutation sobre, sans inventer de signature nominative non fournie dans les consignes).
2. Si l'utilisateur a dicté ou écrit une consigne spécifique dans `<user_instructions>`, intègre fidèlement 100 % de ses indications (horaires, tarifs, décisions, arguments techniques, tutoiement/vouvoiement, signature).
3. Respecte l'orthographe exacte du vocabulaire personnalisé : {', '.join(vocab_terms[:35]) or 'Kaona Speech, Uppwind, Antigravity'}.
4. Ne mets aucun préambule (« Voici une proposition de réponse : ») ni balise Markdown autour du mail."""

    instr_block = (
        f"<user_instructions>\n{user_instructions.strip()}\n</user_instructions>\n\n"
        if user_instructions and user_instructions.strip()
        else ""
    )
    user_prompt = (
        f"<received_email>\n"
        f"{('Objet : ' + eff_subject + chr(10)) if eff_subject else ''}"
        f"{email_text.strip()}\n"
        f"</received_email>\n\n"
        f"{instr_block}"
        f"Rédige la réponse e-mail complète prête à envoyer :"
    )
    return sys_prompt, user_prompt


def build_email_reply_fallback(
    email_text: str,
    user_instructions: str = "",
    tone: str = "professional",
    reply_intent: str = "auto",
    sender_name: str = "",
    subject: str = "",
    dictionary_items: Optional[List[Dict[str, Any]]] = None,
    win_info: Optional[Dict[str, Any]] = None,
    user_display_name: str = "",
) -> Dict[str, Any]:
    """
    Deterministic smart Email Reply generator when offline (or when generating instant quick variants).
    Extracts sender, subject, and language, and builds tailored email replies in French or English.
    """
    meta = parse_email_metadata(email_text, win_info)
    eff_sender = (sender_name or meta["sender_name"] or "").strip()
    first_name = eff_sender.split()[0] if eff_sender else ""
    eff_subject = (subject or meta["subject"] or "").strip()
    if eff_subject and not eff_subject.lower().startswith("re:"):
        reply_subject = f"Re: {eff_subject}"
    else:
        reply_subject = eff_subject or "Re: Votre message"

    signer_full = (user_display_name or "").strip()
    signer_short = signer_full.split()[0] if signer_full else ""

    is_en = (tone == "english") or (meta["detected_lang"] == "en" and tone != "formal")
    clean_instr = ""
    if user_instructions and user_instructions.strip():
        cleaned_i, _ = apply_deterministic_rules(user_instructions.strip(), dictionary_items or [], [])
        clean_instr = (cleaned_i or user_instructions).strip()
        # Strip spoken meta-prefixes like "Dis-lui que " / "Réponds-lui que " / "Tell him that "
        clean_instr = re.sub(
            r"^(?:dis-lui\s+que\s+|dis-leur\s+que\s+|r[ée]ponds(?:-lui)?\s+que\s+|indique(?:-lui)?\s+que\s+|tell\s+(?:him|her|them)\s+that\s+)",
            "",
            clean_instr,
            flags=re.IGNORECASE,
        ).strip()
        if clean_instr and clean_instr[0].islower():
            clean_instr = clean_instr[0].upper() + clean_instr[1:]

    if is_en:
        greeting = f"Hi {first_name}," if first_name else "Hello,"
        if tone == "formal":
            greeting = f"Dear {eff_sender}," if eff_sender else "Hello,"
        closing_sign = f"\n{signer_full}" if signer_full else ""
        closing = (f"Best regards,{closing_sign}") if tone != "concise" else (f"Best,{closing_sign}")
        if clean_instr:
            body_core = f"Thank you for your email.\n\n{clean_instr}\n\nPlease let me know if you need any further information."
        elif reply_intent == "accept":
            body_core = "Thank you for reaching out. That works great for me — I confirm and we can move forward as discussed."
        elif reply_intent == "schedule":
            body_core = "Thank you for your message. I would be happy to discuss this over a quick call — let me know what times work best for you this week."
        elif reply_intent == "clarify":
            body_core = "Thank you for your email. Before we proceed, could you share a few more details regarding your timeline and specific requirements?"
        elif reply_intent == "decline":
            body_core = "Thank you very much for thinking of me and for reaching out. Unfortunately, I won't be able to take this on at the moment, but I hope we can collaborate in the future."
        else:
            body_core = "Thank you for your email and for the details shared. I have noted everything and will get back to you shortly with the next steps."
    else:
        greeting = f"Bonjour {first_name}," if first_name else "Bonjour,"
        if tone == "friendly":
            greeting = f"Salut {first_name}," if first_name else "Bonjour,"
        closing_sign = f"\n{signer_full}" if signer_full else ""
        closing = (
            f"Bien cordialement,{closing_sign}"
            if tone in ("professional", "formal")
            else (f"À très vite,{closing_sign}" if tone == "friendly" else f"Cordialement,{closing_sign}")
        )
        if clean_instr:
            if tone == "concise":
                body_core = f"Merci pour votre message.\n\n{clean_instr}"
            else:
                body_core = (
                    f"Merci pour votre message et pour ces éléments.\n\n"
                    f"{clean_instr}\n\n"
                    f"N'hésitez pas si vous avez la moindre question d'ici là."
                )
        elif reply_intent == "accept":
            body_core = (
                "Merci beaucoup pour votre message.\n\n"
                "C'est tout bon pour moi, je vous confirme mon accord sur ces éléments. "
                "N'hésitez pas à me tenir informé de la prochaine étape."
            )
        elif reply_intent == "schedule":
            body_core = (
                "Merci pour votre message.\n\n"
                "Je serais ravi d'en discuter de vive voix. Quelles seraient vos disponibilités cette semaine pour un point rapide ?"
            )
        elif reply_intent == "clarify":
            body_core = (
                "Merci pour votre message.\n\n"
                "Afin de vous apporter une réponse précise, pourriez-vous me donner quelques précisions complémentaires sur le périmètre et l'échéance souhaitée ?"
            )
        elif reply_intent == "decline":
            body_core = (
                "Je vous remercie vivement pour votre message et votre intérêt.\n\n"
                "Malheureusement, mon planning actuel ne me permet pas de donner une suite favorable dans l'immédiat, mais je reste bien entendu à l'écoute pour de prochains projets."
            )
        else:
            body_core = (
                "Merci beaucoup pour votre message, j'ai bien pris connaissance de l'ensemble de ces éléments.\n\n"
                "Je reviens vers vous très rapidement avec un retour détaillé."
            )

    full_reply = f"{greeting}\n\n{body_core}\n\n{closing}"
    return {
        "subject": reply_subject,
        "sender_name": eff_sender,
        "sender_email": meta["sender_email"],
        "mail_app": meta["mail_app"],
        "detected_lang": "en" if is_en else "fr",
        "reply_body": full_reply,
    }





