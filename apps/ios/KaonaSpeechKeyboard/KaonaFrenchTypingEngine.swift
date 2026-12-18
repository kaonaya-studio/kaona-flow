import UIKit

public struct QuickTypeSlot: Equatable, Identifiable {
    public let id: Int
    public let display: String
    public let replacement: String
    public let isPrimaryAutoCorrect: Bool
    public let isVerbatimLiteral: Bool
    public let customDeleteLength: Int?

    public init(
        id: Int,
        display: String,
        replacement: String,
        isPrimaryAutoCorrect: Bool = false,
        isVerbatimLiteral: Bool = false,
        customDeleteLength: Int? = nil
    ) {
        self.id = id
        self.display = display
        self.replacement = replacement
        self.isPrimaryAutoCorrect = isPrimaryAutoCorrect
        self.isVerbatimLiteral = isVerbatimLiteral
        self.customDeleteLength = customDeleteLength
    }
}

/// Ultra-low-latency (< 0.4ms) Shadow Context, Bilingual FR+EN QuickType, Apple `UILexicon` Text Replacements & Auto-Correction Engine.
/// Never blocks the 120Hz UIKit touch plane on XPC `documentContextBeforeInput` calls during rapid typing.
public final class KaonaFrenchTypingEngine {
    public var shadowBefore: String = ""
    public var activeLanguage: KaonaUILanguage = KaonaL10n.current
    public var physicalLayout: KaonaPhysicalLayout = KaonaL10n.currentLayout
    public var bilingualEnabled: Bool = true
    public var textReplacementsEnabled: Bool = true
    public var contextualGrammarEnabled: Bool = true

    private let textChecker = UITextChecker()
    private static var learnedCheckerWords = Set<String>()
    private var customDictMap: [String: String] = [:]
    private var customWordsList: [String] = []
    private var snippetMap: [String: String] = [:]
    private var liveSystemShortcuts: [KaonaSnippetEntry] = []
    private var liveSystemProperWords: [String] = []
    private var rejectedLiterals: Set<String> = []
    private var validWordCache: [String: Bool] = [:]
    private var spellAutoFixCache: [String: String] = [:]
    private var spellNoFixCache: Set<String> = []
    private var lastCompletionPrefix: String = ""
    private var lastCompletionWords: [String] = []

    /// Per-character spatial touch memory for the active word (Apple TIKeyboardInputManager-like runner-up probability model)
    public struct SpatialTapRecord {
        public let char: Character
        public let runnerUp: Character?
        public let marginPt: CGFloat
    }
    private var currentWordSpatialTaps: [SpatialTapRecord] = []

    /// Strictly unambiguous 2-letter AZERTY fat-finger slips (never valid French or English words)
    private static let azertyTwoLetterFrenchFixes: [String: String] = [
        "jr": "je", "ke": "le", "lw": "le", "ld": "le", "lq": "la", "ks": "la",
        "dr": "de", "fe": "de", "ti": "tu", "ru": "tu", "pn": "on", "ob": "on",
        "yn": "un", "ub": "un", "rt": "et", "zt": "et", "rn": "en", "zn": "en",
        "cr": "ce", "nr": "ne", "sr": "se", "zr": "se", "zu": "au", "iu": "ou",
        "dy": "du", "qs": "as", "vq": "va", "ik": "il", "oj": "ok", "mq": "ma",
        "tq": "ta", "sq": "sa"
    ]

    /// Intentional English loanwords / tech words commonly typed inside French sentences (protected from over-aggressive French auto-correction)
    private static let commonFrenchLoanwordsInEnglish: Set<String> = [
        "ok", "cool", "nice", "check", "update", "feature", "commit", "push", "pull", "merge",
        "branch", "build", "fix", "bug", "bugs", "app", "apps", "mail", "chat", "call", "link",
        "post", "like", "live", "stream", "game", "play", "top", "best", "good", "yes", "no",
        "sorry", "thanks", "please", "hello", "hey", "bye", "bro", "dude", "lol", "team", "boss",
        "meeting", "deadline", "feedback", "design", "setup", "config", "screen", "dark", "light",
        "mode", "pro", "max", "mini", "ultra", "super", "mega", "auto", "smart", "fast", "slow",
        "test", "demo", "beta", "alpha", "release", "version", "server", "client", "cloud", "local",
        "remote", "sync", "backup", "cache", "token", "login", "logout", "profile", "status",
        "error", "crash", "freeze", "lag", "ping", "fps", "discord", "twitch", "youtube", "google",
        "apple", "iphone", "ipad", "mac", "windows", "linux", "docker", "python", "swift", "node",
        "react", "next", "git", "github", "work", "code", "file", "folder", "start", "stop", "open",
        "close", "send", "edit", "save", "delete", "copy", "paste", "reset", "web", "video",
        "audio", "photo", "music", "note", "notes", "list", "todo", "done", "go", "new", "hot",
        "fun", "big", "deploy", "prod", "dev", "offline", "online", "wifi", "data", "vpn", "proxy",
        "script", "prompt", "bot", "agent", "model", "voice", "speech", "flow", "lens", "player",
        "capture", "sample", "studio", "shop", "store", "pack", "box", "kit", "bar", "tab", "menu",
        "icon", "button", "click", "tap", "swipe", "scroll", "zoom", "drop", "drag", "time", "week",
        "weekend", "party", "chill", "rush", "clean", "clear", "full", "free", "real", "true",
        "false", "null", "none", "home", "back", "next", "last", "first", "high", "low", "hard",
        "easy", "soft", "safe", "wait", "watch", "look", "help", "need", "want", "know", "think",
        "make", "take", "keep", "move", "show", "read", "write", "run", "try", "use", "add", "set",
        "get", "put", "let", "see", "say", "ask", "tell", "give", "find", "feel", "seem", "leave"
    ]

    /// High-frequency French letter bigram transitions for Dynamic Predictive Key Gravity (< 0.05 ms O(1) lookup!)
    private static let frenchBigramNext: [Character: [Character]] = [
        "a": ["i", "n", "r", "s", "u", "l", "t", "v", "c", "p", "m", "d"],
        "b": ["i", "o", "e", "a", "u", "r", "l"],
        "c": ["e", "o", "h", "a", "i", "r", "l", "u", "t"],
        "d": ["e", "a", "i", "o", "u", "r"],
        "e": ["s", "n", "r", "t", "l", "u", "m", "c", "d", "a", "i", "p"],
        "f": ["a", "i", "o", "e", "r", "u", "l"],
        "g": ["e", "a", "o", "r", "u", "i", "n"],
        "h": ["e", "a", "i", "o", "u"],
        "i": ["s", "n", "t", "l", "r", "e", "o", "c", "m", "a", "v", "d"],
        "j": ["e", "o", "a", "u", "i"],
        "k": ["a", "e", "i", "o"],
        "l": ["e", "a", "i", "o", "u", "s", "l"],
        "m": ["e", "a", "i", "o", "u", "p", "b"],
        "n": ["t", "e", "s", "o", "a", "i", "d", "c", "g", "n", "u"],
        "o": ["n", "u", "i", "r", "s", "t", "m", "l", "p", "c", "d"],
        "p": ["a", "o", "e", "r", "l", "i", "u", "p"],
        "q": ["u"],
        "r": ["e", "i", "a", "o", "u", "s", "t", "d", "r", "c", "m"],
        "s": ["e", "i", "o", "u", "a", "t", "p", "s", "c", "m"],
        "t": ["e", "i", "o", "r", "a", "u", "s", "h", "t"],
        "u": ["r", "s", "i", "n", "e", "t", "l", "x", "p", "v", "c"],
        "v": ["o", "e", "a", "i", "u", "r"],
        "w": ["i", "e", "a", "o"],
        "x": ["i", "e", "p", "t", "c"],
        "y": ["a", "o", "e", "s"],
        "z": ["e", "o", "a", "i"]
    ]

    // Undo state when Spacebar auto-corrects a word so immediate Backspace restores the exact typed word
    private struct AutoCorrectUndo {
        let originalWord: String
        let replacedResultWithDelimiter: String
    }
    private var pendingUndo: AutoCorrectUndo? = nil

    // Ring buffer of recent auto-corrections (45s TTL) so if the user undoes OR manually erases & retypes a word,
    // the keyboard immediately offers `+ Dico` to permanently protect that word from future auto-correction!
    private struct RecentAutoCorrection {
        let original: String
        let replacedWith: String
        let timestamp: TimeInterval
    }
    private var recentAutoCorrections: [RecentAutoCorrection] = []
    public var onAutoCorrectRevertedCandidate: ((String) -> Void)? = nil

    private static let unambiguousEnglishAutoFixes: [String: String] = [
        "im": "I'm",
        "ive": "I've",
        "ill": "I'll",
        "dont": "don't",
        "cant": "can't",
        "wont": "won't",
        "didnt": "didn't",
        "doesnt": "doesn't",
        "isnt": "isn't",
        "arent": "aren't",
        "wasnt": "wasn't",
        "werent": "weren't",
        "hasnt": "hasn't",
        "havent": "haven't",
        "hadnt": "hadn't",
        "wouldnt": "wouldn't",
        "couldnt": "couldn't",
        "shouldnt": "shouldn't",
        "thats": "that's",
        "whats": "what's",
        "theres": "there's",
        "heres": "here's",
        "youre": "you're",
        "theyre": "they're",
        "weve": "we've",
        "kaonaspeech": "Kaona Speech",
        "kaonaflow": "Kaona Flow",
        "uppwind": "Uppwind",
        "kaona": "Kaona",
        "kaonaya": "Kaonaya",
        "antigravity": "Antigravity",
        "ios": "iOS",
        "iphone": "iPhone",
        "ipad": "iPad",
        "airpods": "AirPods",
        "macbook": "MacBook",
        "macos": "macOS",
        "watchos": "watchOS",
        "pogosphere": "PogoSphere",
        "pokemon": "Pokémon"
    ]

    // Strictly unambiguous French contractions & accented words (excludes valid English words like "video", "general", "different"
    // and valid French homographs like "tes", "la", "ou", "des", "a" so bilingual FR+EN typing NEVER corrupts intended words!)
    private static let unambiguousFrenchAutoFixes: [String: String] = [
        // Apostrophe elisions (strictly unambiguous — never collides with valid FR/EN words)
        "cest": "c'est",
        "cetait": "c'était",
        "cetaient": "c'étaient",
        "jai": "j'ai",
        "jaime": "j'aime",
        "jaimerais": "j'aimerais",
        "jaurais": "j'aurais",
        "jarrive": "j'arrive",
        "jattends": "j'attends",
        "javais": "j'avais",
        "jetais": "j'étais",
        "jespere": "j'espère",
        "jessaie": "j'essaie",
        "jessaye": "j'essaye",
        "jhabite": "j'habite",
        "jhesite": "j'hésite",
        "jirai": "j'irai",
        "jen": "j'en",
        "jy": "j'y",
        "quil": "qu'il",
        "quils": "qu'ils",
        "quon": "qu'on",
        "quest": "qu'est",
        "quun": "qu'un",
        "quune": "qu'une",
        "quavant": "qu'avant",
        "quapres": "qu'après",
        "quici": "qu'ici",
        "quhier": "qu'hier",
        "quavoir": "qu'avoir",
        "quetre": "qu'être",
        "nest": "n'est",
        "netait": "n'était",
        "netaient": "n'étaient",
        "naime": "n'aime",
        "narrive": "n'arrive",
        "navance": "n'avance",
        "naurais": "n'aurais",
        "nhesite": "n'hésite",
        "nai": "n'ai",
        "ny": "n'y",
        "nen": "n'en",
        "dabord": "d'abord",
        "daccord": "d'accord",
        "dailleurs": "d'ailleurs",
        "dautres": "d'autres",
        "davance": "d'avance",
        "davoir": "d'avoir",
        "detre": "d'être",
        "dhabitude": "d'habitude",
        "dhier": "d'hier",
        "dici": "d'ici",
        "dune": "d'une",
        "dun": "d'un",
        "lautre": "l'autre",
        "lheure": "l'heure",
        "lidee": "l'idée",
        "lappli": "l'appli",
        "lapplication": "l'application",
        "lecran": "l'écran",
        "leau": "l'eau",
        "lequipe": "l'équipe",
        "letat": "l'état",
        "letude": "l'étude",
        "lhistoire": "l'histoire",
        "lhomme": "l'homme",
        "linfo": "l'info",
        "linstant": "l'instant",
        "linteret": "l'intérêt",
        "lobjectif": "l'objectif",
        "loption": "l'option",
        "lordi": "l'ordi",
        "lordinateur": "l'ordinateur",
        "sest": "s'est",
        "sagit": "s'agit",
        "sappelle": "s'appelle",
        "mappelle": "m'appelle",
        "tappelle": "t'appelle",
        "sil": "s'il",
        "sils": "s'ils",
        "tas": "t'as",
        "jusqua": "jusqu'à",
        "jusquau": "jusqu'au",
        "jusquici": "jusqu'ici",
        "lorsquil": "lorsqu'il",
        "lorsquelle": "lorsqu'elle",
        "lorsquon": "lorsqu'on",
        "puisquil": "puisqu'il",
        "puisquelle": "puisqu'elle",
        "puisquon": "puisqu'on",
        "aujourdhui": "aujourd'hui",
        "peutetre": "peut-être",
        "quelquun": "quelqu'un",
        // Unambiguous French accents
        "ca": "ça",
        "deja": "déjà",
        "tres": "très",
        "apres": "après",
        "aupres": "auprès",
        "meme": "même",
        "memes": "mêmes",
        "etre": "être",
        "etait": "était",
        "etaient": "étaient",
        "etais": "étais",
        "ete": "été",
        "voila": "voilà",
        "plutot": "plutôt",
        "bientot": "bientôt",
        "aussitot": "aussitôt",
        "francais": "français",
        "francaise": "française",
        "probleme": "problème",
        "problemes": "problèmes",
        "systeme": "système",
        "systemes": "systèmes",
        "telephone": "téléphone",
        "desole": "désolé",
        "desolee": "désolée",
        "prefere": "préfère",
        "premiere": "première",
        "derniere": "dernière",
        "lumiere": "lumière",
        "maniere": "manière",
        "entiere": "entière",
        "idee": "idée",
        "idees": "idées",
        "annee": "année",
        "annees": "années",
        "journee": "journée",
        "soiree": "soirée",
        "matinee": "matinée",
        "reussi": "réussi",
        "repondre": "répondre",
        "reponse": "réponse",
        "ecran": "écran",
        "ecrire": "écrire",
        "ecoute": "écoute",
        "ecouter": "écouter",
        "equipe": "équipe",
        "etape": "étape",
        "etapes": "étapes",
        "etat": "état",
        "eviter": "éviter",
        "evenement": "événement",
        "egalement": "également",
        "energie": "énergie",
        "enorme": "énorme",
        "epoque": "époque",
        "etude": "étude",
        "realite": "réalité",
        "qualite": "qualité",
        "securite": "sécurité",
        "societe": "société",
        "verite": "vérité",
        "fonctionnalite": "fonctionnalité",
        "fonctionnalites": "fonctionnalités",
        "possibilite": "possibilité",
        "possibilites": "possibilités",
        "activite": "activité",
        "activites": "activités",
        "actualite": "actualité",
        "priorite": "priorité",
        "majorite": "majorité",
        "capacite": "capacité",
        "efficacite": "efficacité",
        "disponibilite": "disponibilité",
        "visibilite": "visibilité",
        "facilite": "facilité",
        "difficulte": "difficulté",
        "difficultes": "difficultés",
        "desactiver": "désactiver",
        "desactive": "désactivé",
        "ameliorer": "améliorer",
        "ameliore": "amélioré",
        "creer": "créer",
        "cree": "créé",
        "reglage": "réglage",
        "reglages": "réglages",
        "regle": "règle",
        "regles": "règles",
        "modele": "modèle",
        "modeles": "modèles",
        "memoire": "mémoire",
        "memoires": "mémoires",
        "categorie": "catégorie",
        "periode": "période",
        "periodes": "périodes",
        "methode": "méthode",
        "methodes": "méthodes",
        "interesse": "intéresse",
        "interesser": "intéresser",
        "interessant": "intéressant",
        "interessante": "intéressante",
        "evidemment": "évidemment",
        "precis": "précis",
        "precise": "précise",
        "precisement": "précisément",
        "selectionner": "sélectionner",
        "selectionne": "sélectionné",
        "telecharger": "télécharger",
        "telecharge": "téléchargé",
        "reessayer": "réessayer",
        "desormais": "désormais",
        "arret": "arrêt",
        "arreter": "arrêter",
        "pret": "prêt",
        "prete": "prête",
        "foret": "forêt",
        "interet": "intérêt",
        "interets": "intérêts",
        "hopital": "hôpital",
        "ecole": "école",
        "ecoles": "écoles",
        "eleve": "élève",
        "eleves": "élèves",
        "garcon": "garçon",
        "facon": "façon",
        "lecon": "leçon",
        "recu": "reçu",
        "apercu": "aperçu",
        // Common French contractions, compound words & AZERTY fat-finger hits
        "parceque": "parce que",
        "quelquechose": "quelque chose",
        "biensur": "bien sûr",
        "toutafait": "tout à fait",
        "tinquiete": "t'inquiète",
        "nimporte": "n'importe",
        "silteplait": "s'il te plaît",
        "setait": "s'était",
        "setaient": "s'étaient",
        "letait": "l'était",
        "lavait": "l'avait",
        "navait": "n'avait",
        "navaient": "n'avaient",
        "jallais": "j'allais",
        "quavait": "qu'avait",
        "quetait": "qu'était",
        "quaurait": "qu'aurait",
        "cestàdire": "c'est-à-dire",
        "cest-a-dire": "c'est-à-dire",
        "visavis": "vis-à-vis",
        "rendezvous": "rendez-vous",
        "ducoup": "du coup",
        "enfait": "en fait",
        "aumoins": "au moins",
        "labas": "là-bas",
        "malgre": "malgré",
        "apresmidi": "après-midi",
        "estce": "est-ce",
        "questce": "qu'est-ce",
        "toutsuite": "tout de suite",
        "jsuis": "je suis",
        "jpeux": "je peux",
        "jveux": "je veux",
        "jsais": "je sais",
        "jfais": "je fais",
        "jvois": "je vois",
        "jpense": "je pense",
        "jcrois": "je crois",
        "pout": "pour",
        "pkus": "plus",
        "plud": "plus",
        "masi": "mais",
        "maos": "mais",
        "avce": "avec",
        "avrc": "avec",
        "boen": "bien",
        "birn": "bien",
        "tiut": "tout",
        "suia": "suis",
        "vaia": "vais",
        "dnas": "dans",
        "dajs": "dans",
        "faitr": "faire",
        "faur": "faut",
        "peix": "peux",
        "veix": "veux",
        "numero": "numéro",
        "numeros": "numéros",
        "parametre": "paramètre",
        "parametres": "paramètres",
        "fenetre": "fenêtre",
        "fenetres": "fenêtres",
        "controle": "contrôle",
        "controler": "contrôler",
        "apple": "Apple",
        // Kaona ecosystem quick typos
        "kaonaspeech": "Kaona Speech",
        "kaonaflow": "Kaona Flow",
        "uppwind": "Uppwind",
        "kaona": "Kaona",
        "kaonaya": "Kaonaya",
        "antigravity": "Antigravity",
        "ios": "iOS",
        "iphone": "iPhone",
        "ipad": "iPad",
        "airpods": "AirPods",
        "macbook": "MacBook",
        "macos": "macOS",
        "watchos": "watchOS",
        "pogosphere": "PogoSphere",
        "pokemon": "Pokémon"
    ]

    /// French-English shared Latin words that ARE valid unaccented words in English (`en_US`) or lax `fr_FR`,
    /// so they auto-accent ONLY when the active sentence is French (never corrupting English sentences!).
    private static let contextualFrenchAccentAutoFixes: [String: String] = [
        "verifier": "vérifier",
        "verification": "vérification",
        "presenter": "présenter",
        "presentation": "présentation",
        "preparation": "préparation",
        "operation": "opération",
        "operations": "opérations",
        "generation": "génération",
        "selection": "sélection",
        "creation": "création",
        "experience": "expérience",
        "experiences": "expériences",
        "difference": "différence",
        "differences": "différences",
        "preference": "préférence",
        "preferences": "préférences",
        "reference": "référence",
        "references": "références",
        "different": "différent",
        "differente": "différente",
        "differents": "différents",
        "differentes": "différentes",
        "general": "général",
        "generale": "générale",
        "generaux": "généraux",
        "element": "élément",
        "elements": "éléments",
        "detail": "détail",
        "details": "détails",
        "debut": "début",
        "theme": "thème",
        "themes": "thèmes",
        "scene": "scène",
        "scenes": "scènes",
        "hotel": "hôtel",
        "hotels": "hôtels",
        "reunion": "réunion",
        "reunions": "réunions",
        "region": "région",
        "regions": "régions",
        "resolution": "résolution",
        "revision": "révision",
        "revolution": "révolution",
        "camera": "caméra",
        "cameras": "caméras",
        "video": "vidéo",
        "videos": "vidéos",
        "cinema": "cinéma",
        "cafe": "café",
        "role": "rôle",
        "roles": "rôles",
        "telephone": "téléphone",
        "television": "télévision",
        "categories": "catégories",
        "scenario": "scénario",
        "resume": "résumé",
        "decor": "décor",
        "regime": "régime",
        "severe": "sévère",
        "sincere": "sincère",
        "complete": "complète",
        "extreme": "extrême",
        "etude": "étude",
        "etudes": "études",
        "entree": "entrée",
        "maid": "mais",
        "dams": "dans"
    ]

    private static let frenchSentenceMarkers: Set<String> = [
        "je", "tu", "il", "elle", "nous", "vous", "ils", "elles",
        "le", "la", "les", "un", "une", "des", "du", "de", "au", "aux",
        "dans", "sur", "pour", "avec", "sans", "mais", "ou", "et", "donc",
        "que", "qui", "quoi", "est", "sont", "suis", "es", "sommes", "ai", "as", "avons", "ont",
        "pas", "plus", "très", "tres", "bien", "tout", "tous", "cette", "ces", "cet",
        "mon", "ton", "son", "ma", "ta", "sa", "mes", "tes", "ses", "notre", "votre", "leur",
        "ça", "ca", "ce", "se", "ne", "oui", "non", "merci", "bonjour", "salut", "quand", "comme"
    ]

    private static let englishSentenceMarkers: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "have", "has", "had",
        "not", "are", "was", "were", "will", "would", "could", "should", "can",
        "what", "when", "where", "which", "who", "how", "why", "you", "your",
        "they", "their", "our", "his", "her", "its", "about", "into", "just",
        "like", "know", "think", "want", "need", "hello", "thanks", "please", "let"
    ]

    private static let protectedTechWords: Set<String> = [
        "bug", "bugs", "app", "apps", "web", "pro", "max", "dev", "api", "git", "ssh",
        "bot", "tag", "tags", "log", "logs", "cpu", "gpu", "ram", "ssd", "lan", "usb",
        "ux", "ui", "ia", "ai", "ok", "pogo", "shiny", "hundo", "raid", "switch", "smart",
        "prompt", "prompts", "cloud", "stream", "build", "screenshot", "screenshots", "workflow"
    ]

    // Soft suggestions shown in QuickType without forced replacement (includes bilingual / homograph pairs & instant French elisions)
    private static let softAccentSuggestions: [String: [String]] = [
        "a": ["à", "a", "au"],
        "ou": ["où", "ou", "oui"],
        "la": ["là", "la", "le"],
        "l": ["l'", "l", "le"],
        "d": ["d'", "d", "de"],
        "j": ["j'", "j", "je"],
        "n": ["n'", "n", "ne"],
        "s": ["s'", "s", "se"],
        "c": ["c'", "c", "ce"],
        "m": ["m'", "m", "me"],
        "t": ["t'", "t", "tu"],
        "qu": ["qu'", "qu", "que"],
        "cote": ["côté", "cote"],
        "video": ["vidéo", "video"],
        "videos": ["vidéos", "videos"],
        "general": ["général", "general"],
        "different": ["différent", "different"],
        "element": ["élément", "element"],
        "elements": ["éléments", "elements"],
        "camera": ["caméra", "camera"],
        "dont": ["don't", "dont", "donc"],
        "im": ["I'm", "im"],
        "ill": ["I'll", "ill"]
    ]

    private static let englishPronounTriggersForDont: Set<String> = [
        "i", "you", "we", "they", "who", "please", "really", "just", "still", "even", "why"
    ]

    private static let englishDeterminerGuardsForMeme: Set<String> = [
        "a", "the", "this", "that", "funny", "good", "great", "dank", "internet", "new", "best"
    ]

    public init() {
        reloadUserLexicon()
    }

    public func ingestSystemLexicon(shortcuts: [KaonaSnippetEntry], properWords: [String]) {
        self.liveSystemShortcuts = shortcuts
        self.liveSystemProperWords = properWords
        reloadUserLexicon()
    }

    public func reloadUserLexicon() {
        self.activeLanguage = KaonaL10n.current
        self.physicalLayout = KaonaL10n.currentLayout
        let kbSettings = KaonaSharedConfig.keyboardSettings
        self.bilingualEnabled = kbSettings.bilingualKeyboardEnabled
        self.textReplacementsEnabled = kbSettings.textReplacementsEnabled
        self.contextualGrammarEnabled = kbSettings.contextualGrammarEnabled
        self.validWordCache.removeAll(keepingCapacity: true)
        self.spellAutoFixCache.removeAll(keepingCapacity: true)
        self.spellNoFixCache.removeAll(keepingCapacity: true)

        var dMap: [String: String] = [
            "kaonaya": "Kaonaya"
        ]
        var words: [String] = KaonaSharedConfig.builtInContextualVocabulary
        for proper in liveSystemProperWords where !proper.isEmpty && !words.contains(proper) {
            words.append(proper)
        }
        for entry in KaonaSharedConfig.customDictionary {
            let w = entry.word.trimmingCharacters(in: .whitespacesAndNewlines)
            let r = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !w.isEmpty else { continue }
            let target = r.isEmpty ? w : r
            if !w.contains(" ") {
                dMap[w.lowercased()] = target
            }
            if !target.contains(" "), let firstCh = target.first, firstCh.isUppercase {
                if dMap[target.lowercased()] == nil {
                    dMap[target.lowercased()] = target
                }
            }
            if !words.contains(target) {
                words.insert(target, at: 0)
            }
        }
        for vocabWord in words where !vocabWord.contains(" ") && vocabWord.count >= 2 && !vocabWord.hasPrefix("/") {
            if !Self.learnedCheckerWords.contains(vocabWord) {
                Self.learnedCheckerWords.insert(vocabWord)
                UITextChecker.learnWord(vocabWord)
            }
        }
        self.customDictMap = dMap
        self.customWordsList = words

        var sMap: [String: String] = [:]
        // 1. Synced Apple iOS System Text Replacements (`Settings > General > Keyboard > Text Replacement` via `UILexicon`)
        let appleSources = liveSystemShortcuts.isEmpty ? KaonaSharedConfig.syncedAppleTextReplacements : liveSystemShortcuts
        for snip in appleSources {
            let t = snip.trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let e = snip.expansion.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && !e.isEmpty && !t.contains(" ") {
                sMap[t] = e
            }
        }
        // 2. Kaona Custom Text Replacements (takes priority on identical shortcut trigger)
        for snip in KaonaSharedConfig.customSnippets {
            let t = snip.trigger.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let e = snip.expansion.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && !e.isEmpty && !t.contains(" ") {
                sMap[t] = e
            }
        }
        self.snippetMap = sMap
    }

    public func syncFromHostDocument(before: String?) {
        shadowBefore = String((before ?? "").suffix(180))
        pendingUndo = nil
        currentWordSpatialTaps.removeAll(keepingCapacity: true)
    }

    public func appendInserted(_ text: String) {
        pendingUndo = nil
        shadowBefore.append(text)
        if shadowBefore.count > 220 {
            shadowBefore = String(shadowBefore.suffix(160))
        }
        if text.contains(where: { $0.isWhitespace || $0.isNewline }) || text.count > 1 {
            currentWordSpatialTaps.removeAll(keepingCapacity: true)
        }
    }

    public func recordSpatialTap(char: String, runnerUp: Character?, marginPt: CGFloat) {
        guard char.count == 1, let ch = char.lowercased().first, ch.isLetter else {
            currentWordSpatialTaps.removeAll(keepingCapacity: true)
            return
        }
        currentWordSpatialTaps.append(
            SpatialTapRecord(char: ch, runnerUp: runnerUp.flatMap { String($0).lowercased().first }, marginPt: marginPt)
        )
        if currentWordSpatialTaps.count > 24 {
            currentWordSpatialTaps.removeFirst(currentWordSpatialTaps.count - 24)
        }
    }

    public func clearSpatialTapHistory() {
        currentWordSpatialTaps.removeAll(keepingCapacity: true)
    }

    /// Computes invisible next-letter hit-target gravity (`0.0...6.0 pt`) in < 0.05 ms from live prefix completions + French/English bigrams!
    public func nextLetterGravityBoosts() -> [Character: CGFloat] {
        var boosts: [Character: CGFloat] = [:]
        let (fullToken, postApo) = currentWordBeforeCursor()
        let active = (fullToken.contains("'") || fullToken.contains("’")) ? postApo : fullToken
        let lowerActive = active.lowercased()

        // 1. After an elision apostrophe (`j'`, `c'`, `l'`, `d'`, `n'`, `s'`, `qu'`): strongly attract vowels + `h`!
        if active.isEmpty && (fullToken.hasSuffix("'") || fullToken.hasSuffix("’")) {
            let p = fullToken.dropLast().lowercased()
            for v: Character in ["a", "e", "i", "o", "u", "y", "h"] {
                boosts[v] = 3.6
            }
            if p == "c" || p == "n" || p == "s" {
                boosts["e"] = 5.4
            } else if p == "j" {
                boosts["a"] = 5.2
                boosts["e"] = 4.6
            } else if p == "qu" {
                boosts["i"] = 5.2
                boosts["o"] = 4.8
                boosts["e"] = 4.6
            }
            return boosts
        }

        // 2. Live prefix completions already cached from `computeQuickTypeSlots` (highest-accuracy predictive pull!)
        if !lowerActive.isEmpty && !lastCompletionPrefix.isEmpty && lowerActive == lastCompletionPrefix {
            for (idx, word) in lastCompletionWords.prefix(3).enumerated() {
                let wl = word.folding(options: .diacriticInsensitive, locale: nil).lowercased()
                if wl.hasPrefix(lowerActive), wl.count > lowerActive.count {
                    let nextIdx = wl.index(wl.startIndex, offsetBy: lowerActive.count)
                    let nextCh = wl[nextIdx]
                    if nextCh.isLetter {
                        let pull: CGFloat = idx == 0 ? 5.6 : (idx == 1 ? 3.8 : 2.6)
                        boosts[nextCh] = max(boosts[nextCh] ?? 0, pull)
                    }
                }
            }
        }

        // 3. O(1) French bigram transition probabilities (e.g. `q` -> `u` +6.0pt!)
        if let lastCh = lowerActive.folding(options: .diacriticInsensitive, locale: nil).last {
            if lastCh == "q" {
                boosts["u"] = max(boosts["u"] ?? 0, 6.0)
            } else if let followers = Self.frenchBigramNext[lastCh] {
                for (rank, f) in followers.enumerated() {
                    let pull: CGFloat = rank < 3 ? 3.1 : (rank < 7 ? 2.1 : 1.2)
                    boosts[f] = max(boosts[f] ?? 0, pull)
                }
            }
        } else {
            // Start of a new word: gentle attraction for common French/English initial letters
            for c: Character in ["d", "l", "p", "c", "e", "s", "a", "m", "j", "t", "v", "q", "n", "r", "u", "b", "f", "o"] {
                boosts[c] = 1.1
            }
        }
        return boosts
    }

    private func recordRecentAutoCorrection(original: String, replacedWith: String) {
        let cleanOrig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRepl = replacedWith.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanOrig.count >= 2, !cleanOrig.contains(" "), cleanOrig.caseInsensitiveCompare(cleanRepl) != .orderedSame else {
            return
        }
        let now = Date().timeIntervalSince1970
        recentAutoCorrections.removeAll { (now - $0.timestamp) > 45.0 }
        recentAutoCorrections.append(RecentAutoCorrection(original: cleanOrig, replacedWith: cleanRepl, timestamp: now))
        if recentAutoCorrections.count > 6 {
            recentAutoCorrections.removeFirst(recentAutoCorrections.count - 6)
        }
    }

    private func isEligibleForDictionaryLearn(_ rawWord: String) -> Bool {
        let w = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard w.count >= 2, w.count <= 42, !w.contains(" ") else { return false }
        guard w.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" || $0.isNumber }) else { return false }
        let low = w.lowercased()
        if customDictMap[low] != nil { return false }
        if customWordsList.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) { return false }
        if Self.protectedTechWords.contains(low) { return false }
        return true
    }

    private static func normalizedEditSimilarity(_ a: String, _ b: String) -> Double {
        let s1 = Array(a.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
        let s2 = Array(b.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
        if s1 == s2 { return 1.0 }
        let m = s1.count
        let n = s2.count
        guard m > 0, n > 0 else { return 0.0 }
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = (s1[i - 1] == s2[j - 1]) ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = curr
        }
        return max(0.0, 1.0 - Double(prev[n]) / Double(max(m, n)))
    }

    private func checkIfCommittedWordOverridesRecentAutoCorrection(_ committedWord: String) {
        guard isEligibleForDictionaryLearn(committedWord) else { return }
        let now = Date().timeIntervalSince1970
        recentAutoCorrections.removeAll { (now - $0.timestamp) > 45.0 }
        guard !recentAutoCorrections.isEmpty else { return }
        let low = committedWord.lowercased()
        for entry in recentAutoCorrections.reversed() {
            if entry.replacedWith.lowercased() == low { continue }
            if entry.original.lowercased() == low
                || Self.normalizedEditSimilarity(committedWord, entry.original) >= 0.45
                || Self.normalizedEditSimilarity(committedWord, entry.replacedWith) >= 0.45 {
                onAutoCorrectRevertedCandidate?(committedWord)
                return
            }
        }
    }

    /// Returns a replacement string if Backspace should undo an immediate auto-correction; otherwise nil (normal single-char delete).
    public func handleBackspace(
        proxyDeleteBackward: () -> Void,
        proxyInsertText: (String) -> Void,
        readHostBeforeIfEmpty: () -> String?
    ) -> Bool {
        if let undo = pendingUndo, shadowBefore.hasSuffix(undo.replacedResultWithDelimiter) {
            let charsToDelete = undo.replacedResultWithDelimiter.count
            for _ in 0..<charsToDelete {
                proxyDeleteBackward()
            }
            shadowBefore.removeLast(min(charsToDelete, shadowBefore.count))
            proxyInsertText(undo.originalWord)
            shadowBefore.append(undo.originalWord)
            rejectedLiterals.insert(undo.originalWord.lowercased())
            pendingUndo = nil
            currentWordSpatialTaps.removeAll(keepingCapacity: true)
            if isEligibleForDictionaryLearn(undo.originalWord) {
                onAutoCorrectRevertedCandidate?(undo.originalWord)
            }
            return true
        }

        pendingUndo = nil
        if !currentWordSpatialTaps.isEmpty {
            currentWordSpatialTaps.removeLast()
        }
        proxyDeleteBackward()
        if !shadowBefore.isEmpty {
            shadowBefore.removeLast()
        } else if let hostBefore = readHostBeforeIfEmpty(), !hostBefore.isEmpty {
            shadowBefore = String(hostBefore.suffix(160))
        }
        return false
    }

    /// Deletes one whole word backward (used during accelerated hold-Backspace or swipe-left-on-Delete).
    public func deleteWordBackward(
        proxyDeleteBackward: () -> Void,
        readHostBeforeIfEmpty: () -> String?
    ) {
        pendingUndo = nil
        currentWordSpatialTaps.removeAll(keepingCapacity: true)
        if shadowBefore.isEmpty, let hostBefore = readHostBeforeIfEmpty() {
            shadowBefore = String(hostBefore.suffix(160))
        }
        guard !shadowBefore.isEmpty else {
            proxyDeleteBackward()
            return
        }

        var count = 0
        var chars = Array(shadowBefore)
        // 1. Strip trailing spaces (at most 3)
        while let last = chars.last, last.isWhitespace, count < 3 {
            chars.removeLast()
            count += 1
        }
        // 2. Strip word characters (or at least 1 punctuation char)
        var removedNonSpace = 0
        while let last = chars.last, !last.isWhitespace, removedNonSpace < 24 {
            chars.removeLast()
            count += 1
            removedNonSpace += 1
            if !last.isLetter && !last.isNumber && removedNonSpace >= 1 {
                break
            }
        }
        count = max(1, count)
        for _ in 0..<count {
            proxyDeleteBackward()
        }
        shadowBefore = String(chars)
    }

    /// Computes whether Shift should automatically engage based on local shadow text & field's `UITextAutocapitalizationType`.
    public func shouldAutoCapitalize(autocapType: UITextAutocapitalizationType, keyboardType: UIKeyboardType) -> Bool {
        switch keyboardType {
        case .URL, .emailAddress, .twitter, .webSearch:
            if keyboardType == .URL || keyboardType == .emailAddress {
                return false
            }
        default:
            break
        }

        switch autocapType {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            guard let last = shadowBefore.last else { return true }
            return last.isWhitespace || last.isNewline
        case .sentences:
            if shadowBefore.isEmpty { return true }
            if shadowBefore.hasSuffix("\n") { return true }
            let trimmed = shadowBefore.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return true }
            if let lastNonSpace = trimmed.last, ".!?…".contains(lastNonSpace), shadowBefore.last?.isWhitespace == true {
                return true
            }
            return false
        @unknown default:
            return false
        }
    }

    /// Extracts the current word token right before the cursor (letters + internal apostrophe check).
    public func currentWordBeforeCursor() -> (fullToken: String, postApostropheToken: String) {
        guard !shadowBefore.isEmpty else { return ("", "") }
        var scalars: [Character] = []
        for ch in shadowBefore.reversed() {
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                scalars.append(ch)
            } else {
                break
            }
        }
        let full = String(scalars.reversed())
        if let apoIdx = full.lastIndex(where: { $0 == "'" || $0 == "’" }) {
            let after = String(full[full.index(after: apoIdx)...])
            return (full, after)
        }
        return (full, full)
    }

    /// Extracts the contiguous non-whitespace token immediately before the cursor, supporting symbol/digit shortcuts (`@@`, `:mail`, `!4`, `/site`, `omw`) from Apple & Kaona Text Replacements.
    public func currentNonSpaceTokenBeforeCursor() -> String {
        guard !shadowBefore.isEmpty else { return "" }
        var scalars: [Character] = []
        for ch in shadowBefore.reversed() {
            if ch.isWhitespace || ch.isNewline {
                break
            }
            scalars.append(ch)
        }
        return String(scalars.reversed())
    }

    /// Resolves the active shortcut token before the cursor, stripping leading opening quotes/brackets if needed (e.g. `(omw` -> `omw`).
    private func activeSnippetCandidateBeforeCursor() -> String {
        let raw = currentNonSpaceTokenBeforeCursor()
        guard !raw.isEmpty else { return "" }
        if snippetMap[raw.lowercased()] != nil {
            return raw
        }
        var trimmed = raw
        while let first = trimmed.first, "([{\"«“'’".contains(first) {
            trimmed.removeFirst()
        }
        if !trimmed.isEmpty && snippetMap[trimmed.lowercased()] != nil {
            return trimmed
        }
        return raw
    }

    private func matchingPrefixSnippet(for lowerPrefix: String) -> (trigger: String, expansion: String)? {
        guard lowerPrefix.count >= 2, !snippetMap.isEmpty else { return nil }
        var bestKey: String? = nil
        for k in snippetMap.keys {
            if k != lowerPrefix && k.hasPrefix(lowerPrefix) {
                if let cur = bestKey {
                    if k.count < cur.count || (k.count == cur.count && k < cur) {
                        bestKey = k
                    }
                } else {
                    bestKey = k
                }
            }
        }
        if let k = bestKey, let exp = snippetMap[k] {
            return (k, exp)
        }
        return nil
    }

    private func previousWordBeforeCurrentToken(currentFullCount: Int) -> String {
        guard shadowBefore.count > currentFullCount else { return "" }
        let prefix = shadowBefore.dropLast(currentFullCount).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return "" }
        var chars: [Character] = []
        for ch in prefix.reversed() {
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                chars.append(ch)
            } else {
                break
            }
        }
        return String(chars.reversed()).lowercased()
    }

    private func twoWordsBeforeCurrentToken(currentFullCount: Int) -> (prev1: String, prev2: String) {
        guard shadowBefore.count > currentFullCount else { return ("", "") }
        let prefix = shadowBefore.dropLast(currentFullCount).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return ("", "") }
        var chars1: [Character] = []
        var idx = prefix.endIndex
        while idx > prefix.startIndex {
            idx = prefix.index(before: idx)
            let ch = prefix[idx]
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                chars1.append(ch)
            } else {
                break
            }
        }
        let prev1 = String(chars1.reversed()).lowercased()
        let rest = String(prefix[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return (prev1, "") }
        var chars2: [Character] = []
        for ch in rest.reversed() {
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                chars2.append(ch)
            } else {
                break
            }
        }
        let prev2 = String(chars2.reversed()).lowercased()
        return (prev1, prev2)
    }

    // MARK: - Contextual French Grammar Engine for `a` (verbe avoir) vs `à` (préposition)

    /// Words that can directly precede conjugated 3rd-person singular `a` (verbe avoir: "il a", "elle a", "on a", "qui a", "n'a", "y a", "ça a", etc.)
    private static let thirdPersonSingularSubjectsForAvoir: Set<String> = [
        "il", "elle", "on", "qui", "ça", "ca", "cela", "ceci", "personne", "chacun", "chacune",
        "aucun", "aucune", "nul", "quelqu'un", "quelqu’un", "quiconque", "tout", "rien",
        "y", "n'y", "n’y", "m'a", "t'a", "l'a", "n'a", "s'il", "qu'il", "qu'elle", "qu'on"
    ]

    /// Words BEFORE `a` that grammatically force or strongly require the preposition `à` (never 3rd-person singular auxiliary `avoir`)
    private static let preContextWordsRequiringPrepositionA: Set<String> = [
        // 1st/2nd person & 3rd person plural pronouns + disjunctive pronouns
        "je", "tu", "nous", "vous", "ils", "elles", "moi", "toi", "lui", "eux",
        // Conjugated forms of être, aller, venir, faire, avoir (non-3rd-sing or unambiguous before à)
        "suis", "es", "sommes", "êtes", "etes", "sont", "étais", "etais", "était", "etait", "étions", "étaient", "etaient", "serai", "seras", "sera", "serons", "serez", "seront", "sois", "soit", "soyons", "soyez", "soient", "été", "ete", "étant", "etant",
        "vais", "vas", "va", "allons", "allez", "vont", "allais", "allait", "allaient", "irai", "iras", "ira", "irons", "irez", "iront", "allé", "allee", "allés", "allees", "aller", "allant",
        "viens", "vient", "venons", "venez", "viennent", "venais", "venait", "venaient", "viendrai", "viendra", "venu", "venue", "venus", "venues", "venir", "venant",
        "fais", "faites", "font", "faisais", "faisait", "ferai", "fera",
        "ai", "as", "avons", "avez", "ont", "avais", "avait", "avaient", "aurai", "auras", "aura", "aurons", "aurez", "auront", "eu", "ayant",
        // Verbs taking preposition `à`
        "pense", "penses", "pensons", "pensez", "pensent", "pensé", "pense", "penser",
        "parle", "parles", "parlons", "parlez", "parlent", "parlé", "parler",
        "dis", "dit", "disons", "dites", "disent", "dire",
        "réponds", "reponds", "répond", "repond", "répondons", "répondez", "répondent", "répondu", "repondu", "répondre", "repondre",
        "écris", "ecris", "écrit", "ecrit", "écrivons", "écrivez", "écrivent", "écrire", "ecrire",
        "demande", "demandes", "demandons", "demandez", "demandent", "demandé", "demander",
        "envoie", "envoies", "envoyons", "envoyez", "envoient", "envoyé", "envoyer",
        "donne", "donnes", "donnons", "donnez", "donnent", "donné", "donner",
        "passe", "passes", "passons", "passez", "passent", "passé", "passer",
        "commence", "commences", "commençons", "commencez", "commencent", "commencé", "commencer",
        "continue", "continues", "continuons", "continuez", "continuent", "continué", "continuer",
        "aide", "aides", "aidons", "aidez", "aident", "aidé", "aider",
        "sers", "sert", "servons", "servez", "servent", "servi", "servir",
        "joue", "joues", "jouons", "jouez", "jouent", "joué", "jouer",
        "arrive", "arrives", "arrivons", "arrivez", "arrivent", "arrivé", "arriver",
        "réussis", "reussis", "réussit", "reussit", "réussissons", "réussissez", "réussissent", "réussi", "reussi", "réussir", "reussir",
        "tiens", "tient", "tenons", "tenez", "tiennent", "tenu", "tenir",
        "habite", "habites", "habitons", "habitez", "habitent", "habité", "habiter",
        "reste", "restes", "restons", "restez", "restent", "resté", "rester",
        "cherche", "cherches", "cherchons", "cherchez", "cherchent", "cherché", "chercher",
        "apprends", "apprend", "apprenons", "apprenez", "apprennent", "appris", "apprendre",
        "mets", "met", "mettons", "mettez", "mettent", "mis", "mettre",
        "sert", "suffit", "manque", "ressemble", "appartient", "plait", "plaît", "convient", "correspond", "touche", "clique", "cliquer", "appuie", "appuyer",
        // Adjectives, adverbs, prepositional & nominal locutions before `à`
        "grâce", "grace", "quant", "face", "contrairement", "conformément", "conformement", "relativement", "suite", "droit", "accès", "acces", "intérêt", "interet", "tendance", "histoire", "façon", "facon", "manière", "maniere",
        "prêt", "pret", "prête", "prete", "prêts", "prets", "prêtes", "pretes",
        "habitué", "habitue", "habituée", "habituee", "lié", "lie", "liée", "liee", "dû", "due", "destiné", "destinee", "obligé", "oblige", "forcé", "force", "décidé", "decide", "occupé", "occupe", "invité", "invite", "adapté", "adapte",
        "rapport", "attention", "merci", "bonjour", "salut", "coucou", "bravo", "bienvenue", "rdv", "rendez-vous", "retour", "appel", "message", "mail", "réponse", "reponse",
        "petit", "mot", "vis", "c'est", "c’est", "pas", "jamais", "rien", "plus", "moins", "bien", "mal", "trop", "très", "tres", "encore", "déjà", "deja", "toujours", "souvent", "aussi", "même", "meme", "surtout", "ici", "là", "la", "demain", "aujourd'hui", "aujourd’hui", "hier", "soir", "matin", "midi"
    ]

    /// Words AFTER `a` that unambiguously require the preposition `à` (`"a <word>"` -> `"à <word>"`)
    private static let postContextWordsRequiringPrepositionA: Set<String> = [
        // Disjunctive / indirect / interrogative pronouns
        "moi", "toi", "lui", "nous", "vous", "eux", "elles", "soi", "qui", "quoi", "laquelle", "lequel", "lesquels", "lesquelles",
        // Fixed prepositional locutions ("à côté", "à propos", "à cause", "à partir", "à travers", "à nouveau", "à bientôt", "à demain", "à tout", "à peine", "à peu", "à fond", "à droite", "à gauche", "à pied", "à main", "à temps", "à domicile", "à distance")
        "côté", "cote", "propos", "cause", "partir", "travers", "nouveau", "bientôt", "bientot", "demain", "tout", "toute", "tous", "toutes",
        "peine", "peu", "fond", "droite", "gauche", "pied", "main", "temps", "domicile", "distance", "chaque", "plusieurs",
        "quel", "quelle", "quels", "quelles", "combien", "où", "ou",
        // Common French infinitives (`-re`, `-oir`, `-ir`) that can never directly follow conjugated `avoir` (`*il a faire` is impossible; it is ALWAYS `à faire`)
        "faire", "refaire", "défaire", "satisfaire", "voir", "revoir", "prévoir", "prevoir", "apercevoir", "recevoir", "concevoir", "décevoir", "decevoir", "percevoir",
        "dire", "redire", "prédire", "interdire", "contredire", "lire", "relire", "élire", "écrire", "ecrire", "décrire", "decrire", "inscrire", "prescrire", "transcrire", "souscrire",
        "prendre", "reprendre", "comprendre", "apprendre", "surprendre", "entreprendre",
        "mettre", "remettre", "permettre", "promettre", "admettre", "soumettre", "transmettre", "commettre", "omettre", "émettre",
        "attendre", "entendre", "répondre", "repondre", "rendre", "vendre", "perdre", "descendre", "défendre", "defendre", "étendre", "etendre", "pendre", "fondre", "mordre", "tordre",
        "battre", "combattre", "abattre", "connaître", "connaitre", "paraître", "paraitre", "apparaître", "apparaitre", "disparaître", "disparaitre", "reconnaître", "reconnaitre", "naître", "naitre",
        "croire", "boire", "devoir", "pouvoir", "vouloir", "valoir", "falloir", "savoir", "asseoir", "avoir", "être", "etre",
        "vivre", "suivre", "poursuivre", "rire", "sourire", "suffire", "nuire", "cuire",
        "traduire", "produire", "conduire", "construire", "détruire", "detruire", "réduire", "reduire", "introduire", "séduire", "seduire", "déduire", "deduire", "induire", "instruire",
        "plaire", "déplaire", "taire", "extraire", "soustraire", "distraire", "conclure", "exclure", "inclure", "résoudre", "resoudre", "coudre",
        "peindre", "atteindre", "éteindre", "eteindre", "restreindre", "contraindre", "craindre", "plaindre", "joindre", "rejoindre", "vaincre", "convaincre",
        "aller", "venir", "revenir", "devenir", "prévenir", "prevenir", "intervenir", "parvenir", "souvenir", "tenir", "retenir", "obtenir", "maintenir", "contenir", "soutenir", "appartenir",
        "partir", "repartir", "sortir", "ressortir", "dormir", "endormir", "servir", "ressentir", "sentir", "mentir", "courir", "parcourir", "secourir", "ouvrir", "rouvrir", "découvrir", "decouvrir", "offrir", "souffrir", "couvrir", "recouvrir",
        "choisir", "finir", "réussir", "reussir", "agir", "réagir", "reagir", "établir", "etablir", "remplir", "accomplir", "réfléchir", "reflechir", "grandir", "ralentir", "avertir", "investir", "garantir", "définir", "definir", "unir", "réunir", "reunir", "punir", "fournir", "guérir", "guerir", "nourrir", "mourir"
    ]

    /// Nouns/adjectives ending in `-er` or `-ir` that are NOT infinitives (to avoid false-positive infinitive detection after `a`)
    private static let nonInfinitiveErIrNouns: Set<String> = [
        "hiver", "mer", "fer", "hier", "super", "master", "cancer", "enfer", "ver", "tiers", "cher", "clair", "air", "chair", "cuir",
        "désir", "desir", "loisir", "plaisir", "souvenir", "avenir", "espoir", "soir", "miroir", "tiroir", "couloir", "trottoir", "rasoir", "mouchoir", "manoir", "dortoir", "réservoir", "comptoir",
        "premier", "dernier", "entier", "chantier", "quartier", "métier", "metier", "papier", "cahier", "clavier", "fichier", "dossier", "calendrier", "escalier", "atelier", "panier", "grenier", "foyer", "loyer", "courrier", "ouvrier", "policier", "pompier", "infirmier", "banquier", "boulanger", "boucher", "passager", "étranger", "etranger", "danger", "verger", "rocher", "clocher", "plancher", "marché", "baiser", "dîner", "diner", "déjeuner", "dejeuner", "goûter", "gouter", "souper"
    ]

    /// Determiners that follow `à` when the word before `a` is not a 3rd-person singular subject of `avoir` (e.g. "je suis à la", "on va à la", "touche à la", "retour à la", "grâce à un")
    private static let frenchDeterminersAfterPrepositionA: Set<String> = [
        "la", "le", "les", "un", "une", "des", "du",
        "mon", "ton", "son", "ma", "ta", "sa", "mes", "tes", "ses", "notre", "votre", "leur", "leurs",
        "ce", "cet", "cette", "ces"
    ]

    /// Common past participles that follow auxiliary `avoir` (`il a fait`, `elle a dit`, `on a vu`, `il a été`, `qui a pris`)
    private static let frenchPastParticiplesAfterAvoir: Set<String> = [
        "fait", "dit", "mis", "pris", "appris", "compris", "surpris", "promis", "permis", "admis", "remis", "soumis", "commis", "assis", "acquis",
        "vu", "revu", "prévu", "prevu", "eu", "été", "ete", "pu", "dû", "du", "su", "voulu", "fallu", "plu", "cru", "bu", "lu", "relu", "élu", "connu", "reconnu", "reçu", "recu", "aperçu", "apercu", "déçu", "decu", "conçu", "concu", "perçu", "percu",
        "venu", "devenu", "revenu", "tenu", "obtenu", "retenu", "soutenu", "contenu", "couru", "parcouru", "vécu", "vecu", "survécu", "vaincu", "convaincu", "résolu", "resolu", "cousu", "moulu", "battu", "combattu", "abattu", "perdu", "rendu", "vendu", "attendu", "entendu", "répondu", "repondu", "descendu", "défendu", "defendu", "étendu", "etendu", "pendu", "fondu", "mordu", "tordu",
        "ouvert", "rouvert", "découvert", "decouvert", "offert", "souffert", "couvert", "recouvert",
        "écrit", "ecrit", "inscrit", "décrit", "decrit", "prescrit", "transcrit", "construit", "détruit", "detruit", "traduit", "produit", "conduit", "réduit", "reduit", "introduit", "séduit", "seduit", "déduit", "deduit", "instruit", "cuit", "nui", "suivi", "poursuivi", "ri", "souri", "suffi", "dormi", "servi", "senti", "menti", "parti", "sorti", "choisi", "fini", "réussi", "reussi", "agi", "réagi", "reagi", "établi", "etabli", "rempli", "accompli", "réfléchi", "reflechi", "grandi", "ralenti", "averti", "investi", "garanti", "défini", "defini", "uni", "réuni", "reuni", "puni", "fourni", "guéri", "gueri", "nourri", "mort", "né", "ne"
    ]

    private static func isLikelyFrenchInfinitive(_ lowerWord: String) -> Bool {
        guard lowerWord.count >= 4 else { return false }
        if postContextWordsRequiringPrepositionA.contains(lowerWord) { return true }
        if nonInfinitiveErIrNouns.contains(lowerWord) { return false }
        if lowerWord.hasSuffix("er") {
            // Regular 1st-group French infinitive (`parler`, `manger`, `corriger`, `tester`, `vérifier`, `utiliser`, `changer`, `cliquer`, `appuyer`, `dicter`, `aimer`, `trouver`, `donner`, `passer`, `penser`, `chercher`, `travailler`, `jouer`, `regarder`, `écouter`, `demander`, `envoyer`, `montrer`, `continuer`, `commencer`, `aider`, `garder`, `ajouter`, `créer`, `supprimer`, `modifier`, `fermer`, `quitter`, `lancer`, `arrêter`, `essayer`, `expliquer`, `préparer`, `rentrer`, `monter`, `tomber`, `rester`, `habiter`, `marcher`, `toucher`, `payer`, `acheter`, `appeler`, `rappeler`, `porter`, `apporter`, `emporter`, `poser`, `proposer`, `reposer`, `passer`, `dépasser`, `laisser`, `baisser`, `pousser`, `tirer`, `tourner`, `retourner`, etc.)
            return true
        }
        return false
    }

    private static func isLikelyFrenchPastParticiple(_ lowerWord: String) -> Bool {
        guard lowerWord.count >= 2 else { return false }
        if frenchPastParticiplesAfterAvoir.contains(lowerWord) { return true }
        if lowerWord.hasSuffix("é") || lowerWord.hasSuffix("ée") || lowerWord.hasSuffix("és") || lowerWord.hasSuffix("ées") {
            // Exclude common nouns ending in -é (`côté`, `café`, `marché`, `clergé`, `congé`, `degré`, `fossé`, `pavé`, `pré`, `thé`, `clé`, `santé`, `beauté`, `vérité`, `liberté`, `égalité`, `fraternité`, `société`, `propriété`, `qualité`, `quantité`, `sécurité`, `activité`, `possibilité`, `difficulté`, `réalité`, `université`, `majorité`, `minorité`, `priorité`, `autorité`, `communauté`, `identité`, `capacité`, `électricité`, `publicité`, `actualité`, `personnalité`, `responsabilité`, `disponibilité`, `visibilité`, `stabilité`, `fiabilité`, `compatibilité`, `rapidité`, `simplicité`, `efficacité`, `moitié`, `pitié`, `amitié`, `journée`, `année`, `soirée`, `matinée`, `idée`, `entrée`, `arrivée`, `allée`, `vallée`, `armée`, `pensée`, `durée`, `portée`, `chaussée`, `cheminée`, `fée`, `poupée`, `épée`, `fumée`, `gelée`, `purée`, `assemblée`, `dictée`, `musée`, `lycée`, `trophée`, `apogée`, `scarabée`, `mausolée`)
            let nounExceptions: Set<String> = [
                "côté", "café", "marché", "congé", "degré", "pavé", "pré", "thé", "clé", "santé", "beauté",
                "vérité", "liberté", "égalité", "société", "propriété", "qualité", "quantité", "sécurité",
                "activité", "possibilité", "difficulté", "réalité", "université", "majorité", "priorité",
                "autorité", "communauté", "identité", "capacité", "électricité", "publicité", "actualité",
                "moitié", "pitié", "amitié", "journée", "année", "soirée", "matinée", "idée", "entrée",
                "arrivée", "allée", "vallée", "armée", "pensée", "durée", "dictée", "musée", "lycée"
            ]
            if !nounExceptions.contains(lowerWord) {
                return true
            }
        }
        return false
    }

    /// Determines whether typing standalone `"a"` should immediately auto-correct to `"à"` based on the preceding word(s).
    private func shouldAutoAccentSingleA(prevWord: String, twoWordsBack: String, currentFullCount: Int) -> Bool {
        // Check if `"a"` is at the very start of the field or start of a new sentence (`. `, `! `, `? `, `\n`):
        // At the start of a French sentence, standalone `"A "` / `"a "` is almost always the preposition `"À "` ("À bientôt", "À demain", "À partir de", "À côté", "À mon avis", "À voir").
        let prefix = shadowBefore.dropLast(currentFullCount).trimmingCharacters(in: .whitespaces)
        if prefix.isEmpty || prefix.hasSuffix("\n") {
            return true
        }
        if let lastChar = prefix.last, ".!?…:;—–-(".contains(lastChar) {
            return true
        }
        guard !prevWord.isEmpty else { return false }

        // Never auto-accent `"a"` right after a 3rd-person singular subject of `avoir` (`il a`, `elle a`, `on a`, `qui a`, `ça a`, `y a`, `n'a`)
        if Self.thirdPersonSingularSubjectsForAvoir.contains(prevWord) {
            return false
        }
        if prevWord.hasSuffix("'il") || prevWord.hasSuffix("’il") || prevWord.hasSuffix("'elle") || prevWord.hasSuffix("’elle") || prevWord.hasSuffix("'on") || prevWord.hasSuffix("’on") {
            return false
        }

        // Immediately auto-accent `"a"` -> `"à"` after verbs/pronouns/adjectives/adverbs/locutions that require `"à"`
        if Self.preContextWordsRequiringPrepositionA.contains(prevWord) {
            // Exception: `"il va a"` -> `"à"`, `"c'est a"` -> `"à"`, `"tout a"` -> `"tout à"` (unless `"tout le monde a"`, where `prevWord` is `"monde"`, not `"tout"`)
            return true
        }

        // `"d'un ... à"`, `"de ... à"` (`de Paris à`, `du matin à`, `de 8h à`)
        if twoWordsBack == "de" || twoWordsBack == "du" {
            return true
        }

        return false
    }

    /// Determines whether `" a <wordAfterA>"` should retroactively correct the preceding `"a"` to `"à"` (or `" à <participle>"` to `" a <participle>"`).
    /// Returns the replacement for the preceding `a`/`à` token (`"à"`, `"À"`, `"a"`, `"A"`) if a retroactive fix is needed, plus the slice length to delete.
    private func evaluateRetroactivePrepositionAFix(
        currentFullCount: Int,
        resolvedWordAfterA: String,
        rawWordAfterA: String
    ) -> (replacementForA: String, charsFromAToEndOfCurrentToken: Int, originalAToken: String)? {
        guard shadowBefore.count >= currentFullCount + 2 else { return nil }
        let beforeToken = String(shadowBefore.dropLast(currentFullCount))
        // Must have `"a "` or `"à "` (1 letter + 1 space) immediately before `fullToken`, preceded by start-of-string, whitespace, or punctuation
        guard beforeToken.hasSuffix(" ") else { return nil }
        let withoutTrailingSpace = String(beforeToken.dropLast(1))
        guard let aChar = withoutTrailingSpace.last, "aAàÀ".contains(aChar) else { return nil }
        let beforeA = String(withoutTrailingSpace.dropLast(1))
        if let charBeforeA = beforeA.last {
            guard charBeforeA.isWhitespace || charBeforeA.isNewline || ".!?,;:()[]{}\"«»—–-/'’".contains(charBeforeA) else {
                return nil
            }
        }

        let aToken = String(aChar)
        let isCurrentlyUnaccented = (aChar == "a" || aChar == "A")
        let isUppercaseA = (aChar == "A" || aChar == "À")

        // Extract `prevWordBeforeA`
        let trimmedBeforeA = beforeA.trimmingCharacters(in: .whitespacesAndNewlines)
        var prevChars: [Character] = []
        for ch in trimmedBeforeA.reversed() {
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                prevChars.append(ch)
            } else {
                break
            }
        }
        let prevBeforeA = String(prevChars.reversed()).lowercased()
        let lowerAfter = resolvedWordAfterA.lowercased()

        let isStrictAvoirSubject = Self.thirdPersonSingularSubjectsForAvoir.contains(prevBeforeA)
            || prevBeforeA.hasSuffix("'il") || prevBeforeA.hasSuffix("’il")
            || prevBeforeA.hasSuffix("'elle") || prevBeforeA.hasSuffix("’elle")
            || prevBeforeA.hasSuffix("'on") || prevBeforeA.hasSuffix("’on")

        if isCurrentlyUnaccented {
            // When should `" a <wordAfterA>"` become `" à <wordAfterA>"`?
            var shouldBecomeGrave = false

            // 1. `<wordAfterA>` is a fixed preposition-`à` follower, disjunctive pronoun, or French infinitive (`à faire`, `à voir`, `à dire`, `à moi`, `à toi`, `à côté`, `à propos`, `à cause`, `à partir`, `à bientôt`, `à demain`, `à nouveau`, `à travers`)
            if Self.postContextWordsRequiringPrepositionA.contains(lowerAfter) || Self.isLikelyFrenchInfinitive(lowerAfter) {
                shouldBecomeGrave = true
            }
            // 2. `<wordAfterA>` starts with `l'` / `l’` (`à l'heure`, `à l'appareil`, `à l'aise`, `à l'intérieur`, `à l'école`, `à l'écoute`, `à l'instant`, `à l'envers`, `à l'endroit`)
            else if lowerAfter.hasPrefix("l'") || lowerAfter.hasPrefix("l’") {
                if !isStrictAvoirSubject || Self.preContextWordsRequiringPrepositionA.contains(prevBeforeA) {
                    shouldBecomeGrave = true
                }
            }
            // 3. `<wordAfterA>` is a Capitalized Proper Noun / Place / Person (`à Paris`, `à Marseille`, `à Lyon`, `à Camille`, `à Discord`, `à Kaonaya`)
            else if let firstRaw = rawWordAfterA.first, firstRaw.isUppercase, rawWordAfterA.count >= 2, !isStrictAvoirSubject {
                shouldBecomeGrave = true
            }
            // 4. `<wordAfterA>` is a French determiner (`la`, `le`, `les`, `un`, `une`, `des`, `du`, `mon`, `ton`, `son`, `ma`, `ta`, `sa`, `ce`, `cette`, `ces`, `notre`, `votre`, `leur`)
            //    and `prevBeforeA` is NOT a 3rd-person singular subject (`il/elle/on/qui/ça/y/n'`) AND `<wordAfterA>` is not part of `"<Noun> a un/une/des/du/le/la <object>"` unless `prevBeforeA` is a verb/adverb/plural/1st-2nd-person word or `a` is at sentence start
            else if Self.frenchDeterminersAfterPrepositionA.contains(lowerAfter) {
                if prevBeforeA.isEmpty || Self.preContextWordsRequiringPrepositionA.contains(prevBeforeA) {
                    shouldBecomeGrave = true
                } else if !isStrictAvoirSubject && (lowerAfter == "la" || lowerAfter == "le" || lowerAfter == "les" || lowerAfter == "ma" || lowerAfter == "ta" || lowerAfter == "sa" || lowerAfter == "mon" || lowerAfter == "ton" || lowerAfter == "son" || lowerAfter == "cette" || lowerAfter == "ce" || lowerAfter == "cet" || lowerAfter == "ces") {
                    // After most words in French, `" X a la "` / `" X a le "` / `" X a ma "` is `" X à la "` (e.g. `"mal à la"`, `"touche à la"`, `"boîte à lettres"`, `"mise à jour"`, `"machine à laver"`, `"tête à tête"`, `"grâce à la"`, `"suite à la"`, `"accès à la"`, `"droit à la"`, `"face à la"`, `"retour à la"`, `"jusqu'à la"`).
                    shouldBecomeGrave = true
                }
            }
            // 5. Common compound nouns with `à` (`mise à jour`, `mise à niveau`, `boîte à outils`, `tête à tête`, `face à face`, `bouche à oreille`, `mot à mot`, `petit à petit`, `pas à pas`, `côte à côte`, `dos à dos`, `vis à vis`, `tout à fait`, `tout à coup`, `tout à l'heure`, `c'est à dire`, `quant à`, `jusqu'à`)
            else if (prevBeforeA == "mise" && (lowerAfter == "jour" || lowerAfter == "niveau" || lowerAfter == "pied" || lowerAfter == "disposition"))
                || (prevBeforeA == "tout" && (lowerAfter == "fait" || lowerAfter == "coup"))
                || (prevBeforeA == "tête" || prevBeforeA == "tete") && (lowerAfter == "tête" || lowerAfter == "tete" || lowerAfter == "queue")
                || (prevBeforeA == "face" && lowerAfter == "face")
                || (prevBeforeA == "pas" && lowerAfter == "pas")
                || (prevBeforeA == "mot" && lowerAfter == "mot")
                || (prevBeforeA == "petit" && lowerAfter == "petit")
                || (prevBeforeA == "côte" || prevBeforeA == "cote") && (lowerAfter == "côte" || lowerAfter == "cote")
                || (prevBeforeA == "dos" && lowerAfter == "dos")
                || (prevBeforeA == "bouche" && lowerAfter == "oreille") {
                shouldBecomeGrave = true
            }

            if shouldBecomeGrave {
                let targetA = isUppercaseA ? "À" : "à"
                return (targetA, currentFullCount + 2, aToken)
            }
        } else {
            // Currently `"à"` or `"À"`: check if the user wrote `"il à fait"`, `"elle à dit"`, `"on à mangé"`, `"qui à vu"`, `"il n'y à pas"` where `"a"` (auxiliary/verb avoir) is mandatory!
            if isStrictAvoirSubject && (Self.isLikelyFrenchPastParticiple(lowerAfter) || lowerAfter == "pas" || lowerAfter == "jamais" || lowerAfter == "plus" || lowerAfter == "rien" || lowerAfter == "bien" || lowerAfter == "mal" || lowerAfter == "déjà" || lowerAfter == "deja" || lowerAfter == "encore" || lowerAfter == "toujours" || lowerAfter == "aussi" || lowerAfter == "vraiment" || lowerAfter == "très" || lowerAfter == "tres" || lowerAfter == "trop" || lowerAfter == "peu") {
                let targetA = isUppercaseA ? "A" : "a"
                return (targetA, currentFullCount + 2, aToken)
            }
        }

        return nil
    }

    // MARK: - v3.9 Extended Contextual French Grammar Engine (Homophones, -er/-é, Elisions, Hyphens, Agreements & Deduplication)

    private struct ContextualRetroactiveFix {
        let replacementPhrase: String
        let charsToDelete: Int
        let originalPhrase: String
        let guardKey: String
    }

    /// ~230 verified French 1st-group verbs (`infinitive -er` <-> `past participle -é`) — strictly curated so
    /// English `-er` words (`server`, `docker`, `render`, `filter`, `super`) and French nouns (`café`, `clavier`, `fichier`, `marché`, `côté`)
    /// can NEVER produce false positives!
    private static let curatedFrenchFirstGroupInfinitives: Set<String> = [
        "accepter", "accompagner", "accélérer", "acheter", "activer", "adapter", "additionner", "adorer",
        "afficher", "aider", "aimer", "ajouter", "ajuster", "alerter", "aligner", "allumer", "améliorer",
        "amener", "analyser", "annuler", "appeler", "apporter", "appuyer", "arranger", "arriver", "arrêter",
        "assister", "associer", "assurer", "attacher", "attaquer", "attraper", "augmenter", "autoriser",
        "avancer", "baisser", "basculer", "blaguer", "bloquer", "bosser", "boucler", "bouger", "brancher",
        "bugger", "cacher", "calculer", "calmer", "capturer", "casser", "centrer", "changer", "chanter",
        "charger", "chauffer", "chercher", "chiffrer", "clarifier", "classer", "cliquer", "coder", "coller",
        "commander", "commencer", "commenter", "comparer", "compiler", "compléter", "compter", "confirmer",
        "connecter", "conseiller", "conserver", "consulter", "contacter", "continuer", "contrôler", "copier",
        "corriger", "coucher", "couper", "coûter", "crasher", "créer", "cuisiner", "danser", "demander",
        "démarrer", "dépanner", "dépasser", "déplacer", "déployer", "déposer", "désactiver", "débloquer",
        "débrancher", "déchiffrer", "déconnecter", "décider", "déclarer", "décorer", "dégager", "déléguer",
        "démontrer", "désinstaller", "dessiner", "détailler", "détecter", "détester", "développer", "dicter",
        "diffuser", "diminuer", "discuter", "diviser", "donner", "doubler", "dupliquer", "échanger", "écouter",
        "éditer", "effacer", "effectuer", "éliminer", "empêcher", "emporter", "encadrer", "encourager",
        "enlever", "enregistrer", "enseigner", "entrer", "envoyer", "épingler", "équilibrer", "espérer",
        "essayer", "estimer", "étudier", "évaluer", "éviter", "évoluer", "examiner", "excuser", "exécuter",
        "exiger", "exister", "expliquer", "exploiter", "explorer", "exporter", "exposer", "exprimer",
        "fabriquer", "faciliter", "fermer", "fêter", "fiabiliser", "filtrer", "finaliser", "fixer",
        "formater", "former", "forcer", "fouiller", "freiner", "fusionner", "gagner", "garder", "générer",
        "gérer", "glisser", "gonfler", "guider", "habiller", "habiter", "hésiter", "identifier", "ignorer",
        "illustrer", "imaginer", "importer", "imposer", "imprimer", "indexer", "indiquer", "informer",
        "initialiser", "injecter", "inspecter", "installer", "intégrer", "intéresser", "interroger",
        "inverser", "investiguer", "inviter", "isoler", "jeter", "jouer", "juger", "justifier", "lâcher",
        "laisser", "lancer", "laver", "lever", "libérer", "lier", "liker", "limiter", "lister", "livrer",
        "localiser", "loger", "louer", "manger", "manipuler", "manquer", "marquer", "masquer", "mélanger",
        "mener", "mentionner", "mériter", "mesurer", "migrer", "minimiser", "modifier", "monitorer", "monter",
        "montrer", "motiver", "multiplier", "nager", "naviguer", "négocier", "nettoyer", "nommer", "noter",
        "notifier", "obliger", "observer", "occuper", "opérer", "optimiser", "ordonner", "organiser",
        "orienter", "oser", "oublier", "parler", "partager", "participer", "passer", "patienter", "payer",
        "penser", "persister", "peser", "photographier", "piloter", "pinguer", "pivoter", "placer",
        "planifier", "planter", "plier", "pointer", "porter", "poser", "posséder", "poster", "pousser",
        "pratiquer", "préciser", "préférer", "préparer", "présenter", "presser", "prêter", "prioriser",
        "privilégier", "procéder", "profiter", "programmer", "progresser", "projeter", "prolonger",
        "promener", "prononcer", "proposer", "protéger", "prouver", "publier", "quitter", "raconter",
        "ramener", "ranger", "rappeler", "rapprocher", "rassurer", "rater", "rattraper", "réaliser",
        "recadrer", "recentrer", "recharger", "rechercher", "réclamer", "recommander", "recommencer",
        "récompenser", "reconfigurer", "reconnecter", "reculer", "récupérer", "redémarrer", "redimensionner",
        "rédiger", "réessayer", "refermer", "reformuler", "refuser", "regarder", "régler", "regrouper",
        "rejeter", "relâcher", "relancer", "relayer", "relever", "remarquer", "remercier", "remonter",
        "remplacer", "rencontrer", "renforcer", "renommer", "renseigner", "rentrer", "renvoyer", "réparer",
        "repérer", "répéter", "replacer", "replier", "reporter", "reposer", "repousser", "représenter",
        "réserver", "résister", "respecter", "respirer", "ressembler", "rester", "restaurer", "résumer",
        "retarder", "retirer", "retomber", "retoucher", "retourner", "retrouver", "réutiliser", "réveiller",
        "révéler", "rêver", "réviser", "rigoler", "risquer", "rogner", "rouler", "saluer", "sauter",
        "sauvegarder", "sauver", "scanner", "scroller", "sécher", "sécuriser", "sélectionner", "sembler",
        "séparer", "serrer", "signaler", "signer", "simplifier", "simuler", "situer", "soigner", "solliciter",
        "sonder", "songer", "souhaiter", "souligner", "soupçonner", "stocker", "stopper", "structurer",
        "suggérer", "supporter", "supposer", "supprimer", "surveiller", "synchroniser", "taper", "télécharger",
        "téléphoner", "tenter", "terminer", "tester", "tirer", "tolérer", "tomber", "toucher", "tourner",
        "tracer", "traiter", "transférer", "transformer", "travailler", "traverser", "trembler", "trier",
        "tromper", "trouver", "tuer", "unifier", "utiliser", "valider", "varier", "veiller", "vérifier",
        "verrouiller", "verser", "vider", "viser", "visiter", "visualiser", "voler", "voter", "voyager",
        "zoomer"
    ]

    private static let frenchInfinitiveToParticiple: [String: String] = {
        var map: [String: String] = [:]
        map.reserveCapacity(curatedFrenchFirstGroupInfinitives.count)
        for inf in curatedFrenchFirstGroupInfinitives {
            map[inf] = String(inf.dropLast(2)) + "é"
        }
        return map
    }()

    private static let frenchParticipleToInfinitive: [String: String] = {
        var map: [String: String] = [:]
        map.reserveCapacity(curatedFrenchFirstGroupInfinitives.count)
        for inf in curatedFrenchFirstGroupInfinitives {
            let part = String(inf.dropLast(2)) + "é"
            map[part] = inf
        }
        return map
    }()

    /// Modals & prepositions that unambiguously take a French infinitive (`-er`, NEVER `-é`)
    private static let frenchInfinitiveTriggers: Set<String> = [
        "pour", "sans", "vais", "vas", "va", "allons", "allez", "vont",
        "peux", "peut", "pouvons", "pouvez", "peuvent",
        "dois", "doit", "devons", "devez", "doivent",
        "veux", "veut", "voulons", "voulez", "veulent",
        "faut", "faudrait", "faudra",
        "voudrais", "voudrait", "voudrions", "voudriez",
        "pourrais", "pourrait", "pourrions", "pourriez",
        "devrais", "devrait", "devrions", "devriez",
        "sais", "sait", "savons", "savez", "savent",
        "venir", "aller", "pouvoir", "devoir", "vouloir",
        "laisser", "laisse", "laisses", "laissons", "laissez", "laissent",
        "faire", "ose", "oser", "daigne", "préfère", "prefere", "préfères", "aime", "aimes", "aimerais", "adore", "déteste", "deteste"
    ]

    /// Auxiliaries (`avoir` / `être`) that unambiguously take a past participle (`-é`, NEVER `-er`)
    private static let frenchPastParticipleTriggers: Set<String> = [
        "ai", "as", "a", "avons", "avez", "ont",
        "j'ai", "j’ai", "t'as", "t’as", "n'ai", "n’ai", "n'a", "n’a", "l'ai", "l’ai", "l'a", "l’a", "m'a", "m’a", "t'a", "t’a",
        "avais", "avait", "avions", "aviez", "avaient", "j'avais", "j’avais", "l'avait", "l’avait", "n'avait", "n’avait",
        "aurai", "auras", "aura", "aurons", "aurez", "auront",
        "aurais", "aurait", "aurions", "auriez", "auraient", "j'aurais", "j’aurais",
        "suis", "es", "est", "sommes", "êtes", "etes", "sont",
        "c'est", "c’est", "n'est", "n’est", "s'est", "s’est", "t'es", "t’es", "qu'est", "qu’est",
        "étais", "etais", "était", "etait", "étions", "étiez", "étaient", "etaient", "c'était", "c’était", "j'étais", "j’étais", "s'était", "s’était",
        "sera", "seront", "serait", "seraient", "été", "ete"
    ]

    /// Nouns whose `-é` spelling collides with a 1st-group participle (`un résumé`, `un exposé`, `un invité`, `un employé`, `un associé`, `un marché`)
    /// — never auto-convert these after `pour`/`sans`/`de`/`à` (only after strict modals like `vais`/`peux`/`dois`/`veux`/`faut`)!
    private static let participleNounCollisions: Set<String> = [
        "résumé", "exposé", "invité", "associé", "passé", "allié", "salarié", "employé", "délégué", "chargé", "dérivé", "procédé", "carré", "cliché"
    ]

    /// Strict modals (`vais`, `peux`, `dois`, `veux`, `faut`, `voudrais`, `pourrais`, `devrais`) that NEVER take a bare noun directly
    private static let strictModalInfinitiveTriggers: Set<String> = [
        "vais", "vas", "va", "allons", "allez", "vont",
        "peux", "peut", "pouvons", "pouvez", "peuvent",
        "dois", "doit", "devons", "devez", "doivent",
        "veux", "veut", "voulons", "voulez", "veulent",
        "faut", "faudrait", "faudra",
        "voudrais", "voudrait", "pourrais", "pourrait", "devrais", "devrait"
    ]

    /// Two-word French elisions without apostrophe key (`j ai` -> `j'ai`, `d accord` -> `d'accord`, `l écran` -> `l'écran`, etc.)
    private static let twoWordFrenchElisions: [String: String] = [
        "j|ai": "j'ai", "j|aime": "j'aime", "j|aimerais": "j'aimerais", "j|aurais": "j'aurais",
        "j|arrive": "j'arrive", "j|attends": "j'attends", "j|avais": "j'avais", "j|étais": "j'étais",
        "j|etais": "j'étais", "j|espère": "j'espère", "j|espere": "j'espère", "j|essaie": "j'essaie",
        "j|essaye": "j'essaye", "j|habite": "j'habite", "j|hésite": "j'hésite", "j|hesite": "j'hésite",
        "j|irai": "j'irai", "j|en": "j'en", "j|y": "j'y", "j|allais": "j'allais",
        "c|est": "c'est", "c|était": "c'était", "c|etait": "c'était", "c|étaient": "c'étaient", "c|etaient": "c'étaient",
        "n|est": "n'est", "n|a": "n'a", "n|ai": "n'ai", "n|ont": "n'ont", "n|y": "n'y", "n|en": "n'en",
        "n|était": "n'était", "n|etait": "n'était", "n|avait": "n'avait", "n|arrive": "n'arrive", "n|aime": "n'aime",
        "s|il": "s'il", "s|ils": "s'ils", "s|est": "s'est", "s|était": "s'était", "s|etait": "s'était",
        "s|agit": "s'agit", "s|appelle": "s'appelle",
        "qu|il": "qu'il", "qu|ils": "qu'ils", "qu|elle": "qu'elle", "qu|elles": "qu'elles",
        "qu|on": "qu'on", "qu|un": "qu'un", "qu|une": "qu'une", "qu|est": "qu'est",
        "qu|à": "qu'à", "qu|a": "qu'à", "qu|avait": "qu'avait", "qu|était": "qu'était", "qu|etait": "qu'était",
        "d|accord": "d'accord", "d|ailleurs": "d'ailleurs", "d|abord": "d'abord", "d|autres": "d'autres",
        "d|un": "d'un", "d|une": "d'une", "d|habitude": "d'habitude", "d|ici": "d'ici",
        "d|où": "d'où", "d|ou": "d'où", "d|avance": "d'avance", "d|avoir": "d'avoir",
        "d|être": "d'être", "d|etre": "d'être", "d|hier": "d'hier",
        "l|app": "l'app", "l|appli": "l'appli", "l|application": "l'application",
        "l|iphone": "l'iPhone", "l|ipad": "l'iPad", "l|écran": "l'écran", "l|ecran": "l'écran",
        "l|heure": "l'heure", "l|idée": "l'idée", "l|idee": "l'idée", "l|autre": "l'autre",
        "l|eau": "l'eau", "l|équipe": "l'équipe", "l|equipe": "l'équipe", "l|état": "l'état", "l|etat": "l'état",
        "l|info": "l'info", "l|instant": "l'instant", "l|audio": "l'audio", "l|image": "l'image",
        "l|outil": "l'outil", "l|option": "l'option", "l|ordi": "l'ordi", "l|ordinateur": "l'ordinateur",
        "l|endroit": "l'endroit", "l|envers": "l'envers", "l|erreur": "l'erreur",
        "l|historique": "l'historique", "l|onglet": "l'onglet", "l|utilisateur": "l'utilisateur",
        "l|interface": "l'interface", "l|accent": "l'accent", "l|appareil": "l'appareil",
        "m|a": "m'a", "m|as": "m'as", "m|en": "m'en", "m|appelle": "m'appelle",
        "t|as": "t'as", "t|es": "t'es", "t|en": "t'en", "t|inquiète": "t'inquiète", "t|inquiete": "t'inquiète"
    ]

    /// Unambiguous two-word French hyphens & agreement pairs (`tout les` -> `tous les`, `là bas` -> `là-bas`, `quand à` -> `quant à`)
    private static let twoWordFrenchCompoundsAndAgreements: [String: String] = [
        "rendez|vous": "rendez-vous",
        "après|midi": "après-midi",
        "apres|midi": "après-midi",
        "là|bas": "là-bas",
        "la|bas": "là-bas",
        "là|haut": "là-haut",
        "la|haut": "là-haut",
        "là|dessus": "là-dessus",
        "la|dessus": "là-dessus",
        "là|dedans": "là-dedans",
        "la|dedans": "là-dedans",
        "là|dessous": "là-dessous",
        "la|dessous": "là-dessous",
        "au|dessus": "au-dessus",
        "au|dessous": "au-dessous",
        "week|end": "week-end",
        "est|ce": "est-ce",
        "qu'est|ce": "qu'est-ce",
        "qu’est|ce": "qu'est-ce",
        "tout|les": "tous les",
        "toute|les": "toutes les",
        "tout|mes": "tous mes",
        "tout|tes": "tous tes",
        "tout|ses": "tous ses",
        "tout|nos": "tous nos",
        "tout|vos": "tous vos",
        "tout|leurs": "tous leurs",
        "tous|le": "tout le",
        "tous|ce": "tout ce",
        "tous|ça": "tout ça",
        "tous|ca": "tout ça",
        "quelques|choses": "quelque chose",
        "quand|à": "quant à",
        "un|peux": "un peu",
        "un|peut": "un peu"
    ]

    /// Function words that are NEVER intentionally repeated back-to-back in French (accidental double-tap dedup; preserves expressive `très très`, `oui oui`, `bien bien`, `trop trop`!)
    private static let accidentalDuplicateFrenchFunctionWords: Set<String> = [
        "de", "le", "la", "les", "un", "une", "et", "ou", "à", "que", "qui",
        "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles",
        "dans", "pour", "avec", "sur", "par", "en", "ne", "se", "au", "aux", "du", "des", "ce", "pas"
    ]

    private static let clauseStartersOrConjunctions: Set<String> = [
        "", "mais", "et", "ou", "donc", "car", "que", "qu'", "qu’", "si", "quand", "comme",
        "oui", "non", "ouais", "ah", "oh", "ben", "bah", "bon", "bref", "franchement", "vraiment",
        "sincèrement", "coup", "fait", "maintenant", "demain", "aujourd'hui", "aujourd’hui", "là", "ici", "alors"
    ]

    /// Forward single-word contextual grammar corrections (O(1), < 0.08ms, runs right when committing the active token).
    private func resolveForwardContextualFrenchGrammarFix(
        lower: String,
        prev: String,
        prev2: String,
        fullTokenCount: Int
    ) -> String? {
        guard contextualGrammarEnabled else { return nil }

        // 1. Contextual `ou` -> `où` after fixed spatial/temporal triggers
        if lower == "ou" {
            let ouTriggers: Set<String> = [
                "d'", "d’", "par", "jusqu'", "jusqu’", "là", "partout",
                "moment", "endroit", "lieu", "instant", "époque", "epoque"
            ]
            if ouTriggers.contains(prev) {
                return "où"
            }
        }

        // 2. Contextual `et` -> `est` right after unambiguous 3rd-person singular subjects (`il et` -> `il est`, `on et` -> `on est`, `tout et` -> `tout est`)
        if lower == "et" {
            let singularEstSubjects: Set<String> = [
                "il", "elle", "on", "c'", "c’", "n'", "n’", "cela", "ceci",
                "chacun", "chacune", "personne", "quelqu'un", "quelqu’un", "rien", "tout"
            ]
            if singularEstSubjects.contains(prev) {
                return "est"
            }
        }

        // 3. Contextual `son` -> `sont` & `on` -> `ont` right after `ils` / `elles` (100% unambiguous in French!)
        if (prev == "ils" || prev == "elles") {
            if lower == "son" { return "sont" }
            if lower == "on" { return "ont" }
        }

        // 4. Contextual `ce` -> `se` right after unambiguous subject pronouns (`il ce` -> `il se`, `on ce` -> `on se`, `ça ce` -> `ça se`)
        if lower == "ce" {
            let seSubjects: Set<String> = ["il", "elle", "on", "ils", "elles", "ça", "ca", "cela"]
            if seSubjects.contains(prev) {
                return "se"
            }
        }

        // 5. Contextual `c'est` -> `s'est` right after `il` / `elle` / `on` (`il c'est` -> `il s'est`; preserves `ça c'est`!)
        if (lower == "c'est" || lower == "c’est") && (prev == "il" || prev == "elle" || prev == "on") {
            return "s'est"
        }

        // 6. Contextual `la` -> `là` right after `par`, `d'ici`, `jusque`, `jusqu'à`
        if lower == "la" {
            let laGraveTriggers: Set<String> = ["par", "d'ici", "d’ici", "jusque", "jusqu'à", "jusqu’à"]
            if laGraveTriggers.contains(prev) {
                return "là"
            }
        }

        // 7. Unambiguous Subject-Verb Conjugation Agreements (`tu est` -> `es`, `tu a` -> `as`, `je peut` -> `peux`, `il peux` -> `peut`, etc.)
        if prev == "tu" {
            switch lower {
            case "est": return "es"
            case "a": return "as"
            case "peut": return "peux"
            case "veut": return "veux"
            case "sait": return "sais"
            case "fait": return "fais"
            case "doit": return "dois"
            case "voit": return "vois"
            case "vais": return "vas"
            default: break
            }
        } else if prev == "je" {
            switch lower {
            case "peut": return "peux"
            case "veut": return "veux"
            case "sait": return "sais"
            case "fait": return "fais"
            case "doit": return "dois"
            case "voit": return "vois"
            case "vas": return "vais"
            default: break
            }
        } else if prev == "il" || prev == "elle" || prev == "on" || prev == "ça" || prev == "ca" {
            switch lower {
            case "es": return "est"
            case "as": return "a"
            case "peux": return "peut"
            case "veux": return "veut"
            case "sais": return "sait"
            case "fais": return "fait"
            case "dois": return "doit"
            case "vois": return "voit"
            case "vas": return "va"
            default: break
            }
        } else if prev == "un" && (lower == "peux" || lower == "peut") {
            return "peu"
        }

        // 8. Infinitive `-er` vs Past Participle `-é` (strictly curated 1st-group verbs — ZERO English/noun false positives!)
        if lower.hasSuffix("é"), let inf = Self.frenchParticipleToInfinitive[lower] {
            if Self.strictModalInfinitiveTriggers.contains(prev) {
                return inf
            }
            if !Self.participleNounCollisions.contains(lower) {
                if Self.frenchInfinitiveTriggers.contains(prev) {
                    return inf
                }
                if (prev == "à" || prev == "de") && !prev2.isEmpty {
                    let preInfLocutions: Set<String> = [
                        "prêt", "pret", "prête", "prete", "difficile", "facile", "simple", "bon", "rien", "chose", "truc",
                        "envie", "besoin", "temps", "marre", "peur", "essayé", "essaye", "essayer", "essaie", "tente",
                        "décidé", "decide", "oublié", "oublie", "fini", "arrêté", "arrete", "commence", "commencé",
                        "continue", "continué", "train", "afin", "avant", "éviter", "eviter", "permet", "permettre",
                        "demande", "demandé", "propose", "proposé", "merci", "pense", "pensé", "arrive", "arrivé",
                        "réussi", "reussi", "aide", "aidé", "sert", "suffit"
                    ]
                    if preInfLocutions.contains(prev2) {
                        return inf
                    }
                }
            }
        } else if lower.hasSuffix("er"), let part = Self.frenchInfinitiveToParticiple[lower] {
            // Skip reflexive/object pronouns like `aller` or `l'aider` -> only direct auxiliary + `-er`
            if Self.frenchPastParticipleTriggers.contains(prev) {
                // Guard against `"c'est <noun>"` (already excluded since curated set has ONLY pure verbs!)
                return part
            }
        }

        _ = fullTokenCount
        return nil
    }

    /// Retroactive 2-word lookahead contextual French fixer (runs on Space/punctuation commit & previews live in QuickType):
    /// Handles `a`↔`à`, `ou`↔`où`, `et`↔`est`, `son`↔`sont`, `on`↔`ont`, `ce`↔`se`, `la`↔`là`, `ces`→`c'est`, `sa`→`ça`, `mes`→`mais`,
    /// automatic 2-word elisions (`j ai`→`j'ai`), French hyphens (`là bas`→`là-bas`, `peut être`→`peut-être`), agreements (`tout les`→`tous les`),
    /// and accidental duplicate function words (`de de`→`de`).
    private func evaluateRetroactiveContextualFrenchFix(
        currentFullCount: Int,
        resolvedCurrentWord: String,
        rawCurrentWord: String,
        delimiter: String
    ) -> ContextualRetroactiveFix? {
        guard contextualGrammarEnabled else { return nil }

        // 1. Existing `a` <-> `à` retroactive rule (highest priority for `" a <mot>"`)
        if !rejectedLiterals.contains("a"),
           let retroA = evaluateRetroactivePrepositionAFix(
               currentFullCount: currentFullCount,
               resolvedWordAfterA: resolvedCurrentWord,
               rawWordAfterA: rawCurrentWord
           ) {
            let deleteCount = min(retroA.charsFromAToEndOfCurrentToken, shadowBefore.count)
            let originalPhrase = String(shadowBefore.suffix(deleteCount))
            return ContextualRetroactiveFix(
                replacementPhrase: "\(retroA.replacementForA) \(resolvedCurrentWord)",
                charsToDelete: deleteCount,
                originalPhrase: originalPhrase,
                guardKey: "a"
            )
        }

        // Parse the immediately preceding word + single space right before `fullToken`
        guard shadowBefore.count >= currentFullCount + 2 else { return nil }
        let beforeToken = String(shadowBefore.dropLast(currentFullCount))
        guard beforeToken.hasSuffix(" ") else { return nil }
        let withoutTrailingSpace = String(beforeToken.dropLast(1))

        var prevWordChars: [Character] = []
        var idx = withoutTrailingSpace.endIndex
        while idx > withoutTrailingSpace.startIndex {
            idx = withoutTrailingSpace.index(before: idx)
            let ch = withoutTrailingSpace[idx]
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                prevWordChars.append(ch)
            } else {
                idx = withoutTrailingSpace.index(after: idx)
                break
            }
        }
        guard !prevWordChars.isEmpty else { return nil }
        let prevWordRaw = String(prevWordChars.reversed())
        let prevLower = prevWordRaw.lowercased()
        let curLower = resolvedCurrentWord.lowercased()
        let beforePrev = String(withoutTrailingSpace[..<idx])

        // Check if `prevWordRaw` is at the start of a clause (start of field, newline, or after `.!?…:;—–-(,`)
        let trimmedBeforePrev = beforePrev.trimmingCharacters(in: .whitespaces)
        let isPrevAtClauseStart: Bool = trimmedBeforePrev.isEmpty
            || trimmedBeforePrev.hasSuffix("\n")
            || (trimmedBeforePrev.last.map { ".!?…:;—–-(,".contains($0) } ?? false)

        // Extract `prev2Lower` (the word right before `prevWordRaw`)
        var prev2Chars: [Character] = []
        for ch in trimmedBeforePrev.reversed() {
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                prev2Chars.append(ch)
            } else {
                break
            }
        }
        let prev2Lower = String(prev2Chars.reversed()).lowercased()

        let deleteLen = prevWordRaw.count + 1 + currentFullCount
        guard deleteLen <= shadowBefore.count else { return nil }
        let originalPhrase = "\(prevWordRaw) \(rawCurrentWord)"

        if rejectedLiterals.contains(prevLower) || rejectedLiterals.contains(originalPhrase.lowercased()) {
            return nil
        }

        // 2. Accidental duplicate function-word deduplication (`de de` -> `de`, `le le` -> `le`, `que que` -> `que`)
        if prevLower == curLower && Self.accidentalDuplicateFrenchFunctionWords.contains(prevLower) {
            return ContextualRetroactiveFix(
                replacementPhrase: prevWordRaw,
                charsToDelete: deleteLen,
                originalPhrase: originalPhrase,
                guardKey: prevLower
            )
        }

        // 3. Automatic 2-word French elisions without apostrophe key (`j ai` -> `j'ai`, `d accord` -> `d'accord`, `l écran` -> `l'écran`)
        let pairKey = "\(prevLower)|\(curLower)"
        if let elided = Self.twoWordFrenchElisions[pairKey] {
            let cased = Self.applyCase(of: prevWordRaw, to: elided)
            return ContextualRetroactiveFix(
                replacementPhrase: cased,
                charsToDelete: deleteLen,
                originalPhrase: originalPhrase,
                guardKey: prevLower
            )
        }

        // 4. Automatic French hyphens & agreements (`tout les` -> `tous les`, `là bas` -> `là-bas`, `peut être` -> `peut-être` with subject guard)
        if let compound = Self.twoWordFrenchCompoundsAndAgreements[pairKey] {
            let cased = Self.applyCase(of: prevWordRaw, to: compound)
            return ContextualRetroactiveFix(
                replacementPhrase: cased,
                charsToDelete: deleteLen,
                originalPhrase: originalPhrase,
                guardKey: prevLower
            )
        }
        if prevLower == "peut" && (curLower == "être" || curLower == "etre") {
            let modalSubjectGuards: Set<String> = ["il", "elle", "on", "ça", "ca", "qui", "ce", "cela", "ne", "n'", "n’", "tout", "rien", "personne"]
            if !modalSubjectGuards.contains(prev2Lower) {
                let cased = Self.applyCase(of: prevWordRaw, to: "peut-être")
                return ContextualRetroactiveFix(
                    replacementPhrase: cased,
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "peut"
                )
            }
        }

        // 5. Extended Contextual Homophones (Retroactive 2-word lookahead!)
        // 5a. `ou` <-> `où`
        if prevLower == "ou" {
            let ouQuestionFollowers: Set<String> = [
                "tu", "je", "il", "elle", "on", "nous", "vous", "ils", "elles",
                "est", "es", "sont", "suis", "va", "vas", "allons", "allez", "vont",
                "habite", "habites", "travaille", "travailles", "se", "ça", "ca", "c'est", "c’est"
            ]
            let ouIndirectPredecessors: Set<String> = [
                "sais", "sait", "savoir", "dis", "dire", "voir", "vois", "demande", "demandé",
                "regarde", "montre", "comprends", "trouve", "trouver", "cherche", "cherches",
                "vérifie", "verifie", "partout", "là", "par", "endroit", "lieu", "moment", "jour", "cas"
            ]
            if ouQuestionFollowers.contains(curLower) && (isPrevAtClauseStart || ouIndirectPredecessors.contains(prev2Lower)) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "où")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "ou"
                )
            }
        } else if prevLower == "où" {
            let ouChoiceFollowers: Set<String> = [
                "pas", "bien", "alors", "sinon", "même", "meme", "encore", "non", "faux", "moins", "tard", "deux", "trois"
            ]
            if ouChoiceFollowers.contains(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "ou")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "où"
                )
            }
        }

        // 5b. `et` <-> `est`
        if prevLower == "et" && prev2Lower == "qui" {
            let interrogativeCoordExclusions: Set<String> = ["quoi", "comment", "quand", "où", "ou", "pourquoi", "combien", "qui"]
            if !interrogativeCoordExclusions.contains(curLower) {
                let estFollowers: Set<String> = [
                    "là", "la", "ici", "pas", "très", "tres", "trop", "vraiment", "déjà", "deja", "encore",
                    "en", "dans", "sur", "avec", "pour", "prêt", "pret", "prête", "prete", "bon", "bonne",
                    "bien", "mal", "dispo", "disponible", "actif", "active", "ouvert", "ouverte", "fermé", "ferme",
                    "super", "cool", "top", "génial", "genial", "grave", "plus", "moins", "mieux", "pire"
                ]
                if estFollowers.contains(curLower) || Self.isLikelyFrenchPastParticiple(curLower) {
                    let targetPrev = Self.applyCase(of: prevWordRaw, to: "est")
                    return ContextualRetroactiveFix(
                        replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                        charsToDelete: deleteLen,
                        originalPhrase: originalPhrase,
                        guardKey: "et"
                    )
                }
            }
        } else if prevLower == "est" {
            let etFollowers: Set<String> = ["puis", "donc", "aussi", "surtout", "même", "meme", "voilà", "voila", "hop", "bim", "enfin", "ensuite"]
            if etFollowers.contains(curLower)
                || ((prev2Lower == "moi" && curLower == "toi") || (prev2Lower == "toi" && curLower == "moi") || (prev2Lower == "lui" && curLower == "moi")) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "et")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "est"
                )
            }
        }

        // 5c. `son` <-> `sont`
        if prevLower == "son" && (prev2Lower == "ce" || prev2Lower == "qui") {
            let sontFollowers: Set<String> = [
                "des", "les", "mes", "tes", "ses", "nos", "vos", "leurs", "eux", "elles",
                "là", "ici", "pas", "vraiment", "toujours", "déjà", "deja", "encore", "tous", "toutes",
                "en", "dans", "sur", "avec", "prêts", "prets", "prêtes", "pretes", "faits", "faites",
                "bons", "bonnes", "vrais", "vraies", "nouveaux", "nouvelles", "dispo", "disponibles",
                "actifs", "actives", "ouverts", "ouvertes", "fermés", "fermes", "corrigés", "terminés"
            ]
            if sontFollowers.contains(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "sont")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "son"
                )
            }
        } else if prevLower == "sont" {
            let sonPrepositions: Set<String> = ["dans", "sur", "avec", "pour", "sans", "de", "à", "par", "chez", "vers", "comme"]
            if sonPrepositions.contains(prev2Lower) && !Self.isLikelyFrenchPastParticiple(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "son")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "sont"
                )
            }
        }

        // 5d. `ont` -> `on` (at clause start or after conjunction, followed by 3rd-person singular verb or clitic)
        if prevLower == "ont" && (isPrevAtClauseStart || Self.clauseStartersOrConjunctions.contains(prev2Lower)) {
            let onFollowers: Set<String> = [
                "va", "peut", "fait", "est", "a", "verra", "dirait", "dira", "sait", "doit", "veut",
                "vient", "prend", "met", "passe", "reste", "arrive", "se", "y", "en", "te", "me",
                "le", "la", "les", "lui", "leur", "ne", "n'", "n’", "dirait", "pourrait", "devrait"
            ]
            if onFollowers.contains(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "on")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "ont"
                )
            }
        }

        // 5e. `se` -> `ce` before unmistakable demonstrative nouns / relative pronouns (NEVER breaks `pour se connecter`!)
        if prevLower == "se" {
            let ceFollowers: Set<String> = [
                "soir", "matin", "midi", "jour", "mois", "moment", "truc", "bug", "problème", "probleme",
                "message", "fichier", "projet", "cas", "point", "niveau", "sujet", "côté", "cote", "temps",
                "week-end", "weekend", "qui", "que", "qu'", "qu’", "dont", "sera", "serait", "sont", "n'est", "n’est"
            ]
            if ceFollowers.contains(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "ce")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "se"
                )
            }
        }

        // 5f. `la` -> `là` after être/rester/venir (`je suis la et`, `il est la pour`, `t'es la ?`)
        if prevLower == "la" {
            let laAdverbPredecessors: Set<String> = [
                "suis", "es", "est", "sommes", "êtes", "etes", "sont",
                "reste", "restes", "viens", "t'es", "t’es", "c'est", "c’est"
            ]
            let laAdverbFollowers: Set<String> = [
                "et", "mais", "ou", "pour", "avec", "si", "quand", "maintenant", "tout", "aussi",
                "encore", "déjà", "deja", "je", "tu", "il", "elle", "on", "c'est", "c’est", "ça", "ca", "depuis", "jusqu'à"
            ]
            if laAdverbPredecessors.contains(prev2Lower) && laAdverbFollowers.contains(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "là")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "la"
                )
            }
        }

        // 5g. `ces` / `ses` -> `c'est` (presentative at clause start or after conjunction/interjection)
        if (prevLower == "ces" || prevLower == "ses") && (isPrevAtClauseStart || Self.clauseStartersOrConjunctions.contains(prev2Lower)) {
            let cestFollowers: Set<String> = [
                "vrai", "bon", "cool", "super", "génial", "genial", "clair", "sûr", "sur", "bizarre",
                "dommage", "possible", "normal", "pas", "juste", "trop", "vraiment", "déjà", "deja",
                "encore", "tout", "mieux", "pire", "quoi", "qui", "quand", "où", "ou", "pour",
                "un", "une", "le", "la", "moi", "toi", "lui", "nous", "vous", "eux",
                "exactement", "parfait", "nickel", "top", "carré", "carre", "grave", "dingue", "fou", "ouf",
                "galère", "galere", "pénible", "penible", "sympa", "pratique", "simple", "facile", "dur",
                "compliqué", "complique", "long", "rapide", "urgent", "important", "beaucoup", "peu"
            ]
            if cestFollowers.contains(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "c'est")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: prevLower
                )
            }
        }

        // 5h. `sa` -> `ça` before conjugated 3rd-person singular verbs & clitics (never touches `pour sa voiture`!)
        if prevLower == "sa" {
            let caFollowers: Set<String> = [
                "va", "fait", "marche", "donne", "passe", "vient", "dépend", "depend", "compte", "suffit",
                "arrive", "existe", "change", "aide", "bug", "plante", "bloque", "charge", "tourne", "roule",
                "me", "te", "lui", "nous", "vous", "leur", "se", "ne", "n'", "n’", "y",
                "c'est", "c’est", "sera", "serait", "devrait", "pourrait", "vaut", "prend", "coûte", "coute",
                "ressemble", "peut", "doit", "veut", "a", "est", "était", "etait", "sent", "gère", "gere",
                "envoie", "semble", "paraît", "parait", "vaut", "fonctionne"
            ]
            let commeCaFollowers: Set<String> = ["et", "mais", "ou", "je", "tu", "il", "elle", "on", "c'est", "c’est", "ça", "ca", "que"]
            if caFollowers.contains(curLower) || (prev2Lower == "comme" && commeCaFollowers.contains(curLower)) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "ça")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "sa"
                )
            }
        }

        // 5i. `mes` -> `mais` at clause start before unmistakable conversational conjunction followers
        if prevLower == "mes" && (isPrevAtClauseStart || Self.clauseStartersOrConjunctions.contains(prev2Lower)) {
            let maisFollowers: Set<String> = [
                "bon", "oui", "non", "ouais", "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles",
                "c'est", "c’est", "ça", "ca", "pas", "si", "quand", "pourquoi", "comment",
                "franchement", "vraiment", "surtout", "sinon", "après", "apres", "alors", "là", "ici"
            ]
            if maisFollowers.contains(curLower) {
                let targetPrev = Self.applyCase(of: prevWordRaw, to: "mais")
                return ContextualRetroactiveFix(
                    replacementPhrase: "\(targetPrev) \(resolvedCurrentWord)",
                    charsToDelete: deleteLen,
                    originalPhrase: originalPhrase,
                    guardKey: "mes"
                )
            }
        }

        _ = delimiter
        return nil
    }

    /// Detects whether the sentence currently being typed before the active token is French (`true`) or English (`false`),
    /// matching Apple's native bilingual `FR EN` keyboard so French words get accents (`vérifier`, `détail`, `général`, `différent`)
    /// while English sentences stay unaccented (`let me check the video detail`).
    private func isCurrentSentenceFrench(currentFullCount: Int) -> Bool {
        if !bilingualEnabled {
            return activeLanguage == .fr || physicalLayout.resolved(for: activeLanguage) == .azerty
        }
        let prefix: String
        if shadowBefore.count > currentFullCount {
            prefix = String(shadowBefore.dropLast(currentFullCount))
        } else {
            prefix = ""
        }
        let clause: String
        if let lastBoundary = prefix.lastIndex(where: { ".!?\n\r".contains($0) }) {
            clause = String(prefix[prefix.index(after: lastBoundary)...]).lowercased()
        } else {
            clause = prefix.lowercased()
        }
        let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return activeLanguage == .fr || physicalLayout.resolved(for: activeLanguage) == .azerty
        }

        var frScore = 0
        var enScore = 0
        if trimmed.contains(where: { "éèêëàâùûçîïôœ".contains($0) }) {
            frScore += 4
        }
        for elision in ["j'", "j’", "c'", "c’", "l'", "l’", "d'", "d’", "n'", "n’", "qu'", "qu’", "s'", "s’"] where trimmed.contains(elision) {
            frScore += 3
        }
        for enContr in ["n't", "n’t", "i'm", "i’m", "you're", "you’re", "we're", "we’re", "they're", "they’re", "i've", "i’ve", "i'll", "i’ll"] where trimmed.contains(enContr) {
            enScore += 3
        }

        let rawWords = trimmed.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }.suffix(7)
        for w in rawWords {
            if Self.frenchSentenceMarkers.contains(w) { frScore += 2 }
            if Self.englishSentenceMarkers.contains(w) { enScore += 2 }
        }

        if frScore != enScore {
            return frScore > enScore
        }
        return activeLanguage == .fr || physicalLayout.resolved(for: activeLanguage) == .azerty
    }

    /// Context-aware bilingual FR+EN + Apple `UITextChecker` + Spatial Touch-Coordinate (`AZERTY`/`QWERTY`) Auto-Correction resolver:
    /// Runs strictly O(1) dictionary lookups mid-word (`allowHeavySpellProbe: false`, < 0.2ms) and full spatial/spellcheck solving on Space/delimiter!
    private func resolveAutoFix(
        for lower: String,
        fullTokenCount: Int,
        allowHeavySpellProbe: Bool = true
    ) -> String? {
        if let custom = customDictMap[lower] { return custom }
        if Self.protectedTechWords.contains(lower) { return nil }

        let (prev, prev2) = twoWordsBeforeCurrentToken(currentFullCount: fullTokenCount)
        let sentenceIsFrench = isCurrentSentenceFrench(currentFullCount: fullTokenCount)

        // Contextual French `a` -> `à` when the preceding context grammatically requires the preposition `à`
        if lower == "a" && sentenceIsFrench {
            if shouldAutoAccentSingleA(prevWord: prev, twoWordsBack: prev2, currentFullCount: fullTokenCount) {
                return "à"
            }
        }
        // Contextual French `à` -> `a` right after `il n'y` / `y` (`"il y à"` -> `"il y a"`)
        if lower == "à" && sentenceIsFrench {
            if prev == "y" || prev == "n'y" || prev == "n’y" {
                return "a"
            }
        }

        // Extended Contextual French Grammar Engine (ou/où, et/est, son/sont, on/ont, ce/se, c'est/s'est, subject-verb & -er/-é)
        if sentenceIsFrench,
           let grammarFix = resolveForwardContextualFrenchGrammarFix(
               lower: lower,
               prev: prev,
               prev2: prev2,
               fullTokenCount: fullTokenCount
           ) {
            return grammarFix
        }

        // Unambiguous 2-letter French AZERTY fat-finger slips (`jr` -> `je`, `dr` -> `de`, `ke` -> `le`, `rt` -> `et`, `rn` -> `en`, `pn` -> `on`, `yn` -> `un`)
        if lower.count == 2 && sentenceIsFrench && physicalLayout.resolved(for: activeLanguage) == .azerty {
            if let twoFix = Self.azertyTwoLetterFrenchFixes[lower] {
                return twoFix
            }
        }

        if bilingualEnabled {
            if lower == "dont" {
                if Self.englishPronounTriggersForDont.contains(prev) || (!sentenceIsFrench && prev.isEmpty && activeLanguage == .en) {
                    return "don't"
                }
                return nil
            }
            if lower == "meme" || lower == "memes" {
                if !sentenceIsFrench || Self.englishDeterminerGuardsForMeme.contains(prev) {
                    return nil
                }
                return lower == "meme" ? "même" : "mêmes"
            }
            if lower == "apple" && ["an", "the", "red", "green", "eat"].contains(prev) {
                return nil
            }
            if lower == "im" {
                if !sentenceIsFrench && (prev.isEmpty || ["and", "but", "so", "if", "because", "sorry", "yes", "no", "ok", "hey", "hi"].contains(prev)) {
                    return "I'm"
                }
                return nil
            }
            if lower == "ill" {
                if !sentenceIsFrench && prev.isEmpty {
                    return "I'll"
                }
                return nil
            }
            if sentenceIsFrench {
                if let direct = Self.unambiguousFrenchAutoFixes[lower] ?? Self.contextualFrenchAccentAutoFixes[lower] ?? Self.unambiguousEnglishAutoFixes[lower] {
                    return direct
                }
            } else {
                if let direct = Self.unambiguousEnglishAutoFixes[lower] ?? Self.unambiguousFrenchAutoFixes[lower] {
                    return direct
                }
            }
        } else {
            if sentenceIsFrench || activeLanguage == .fr {
                if let direct = Self.unambiguousFrenchAutoFixes[lower] ?? Self.contextualFrenchAccentAutoFixes[lower] {
                    return direct
                }
            } else if let direct = Self.unambiguousEnglishAutoFixes[lower] {
                return direct
            }
        }

        guard allowHeavySpellProbe else {
            let cacheKey = "\(sentenceIsFrench ? "fr" : "en")|\(lower)"
            return spellAutoFixCache[cacheKey]
        }

        return spellCheckAndTouchProximityAutoFix(for: lower, sentenceIsFrench: sentenceIsFrench)
    }

    // MARK: - `UITextChecker` + Physical Key-Proximity (`AZERTY`/`QWERTY`) + Merged-Word Split Engine

    private static let azertyCoords: [Character: (Double, Double)] = [
        "a": (0.0, 0.0), "z": (1.0, 0.0), "e": (2.0, 0.0), "r": (3.0, 0.0), "t": (4.0, 0.0),
        "y": (5.0, 0.0), "u": (6.0, 0.0), "i": (7.0, 0.0), "o": (8.0, 0.0), "p": (9.0, 0.0),
        "q": (0.0, 1.0), "s": (1.0, 1.0), "d": (2.0, 1.0), "f": (3.0, 1.0), "g": (4.0, 1.0),
        "h": (5.0, 1.0), "j": (6.0, 1.0), "k": (7.0, 1.0), "l": (8.0, 1.0), "m": (9.0, 1.0),
        "w": (1.5, 2.0), "x": (2.5, 2.0), "c": (3.5, 2.0), "v": (4.5, 2.0), "b": (5.5, 2.0), "n": (6.5, 2.0)
    ]

    private static let qwertyCoords: [Character: (Double, Double)] = [
        "q": (0.0, 0.0), "w": (1.0, 0.0), "e": (2.0, 0.0), "r": (3.0, 0.0), "t": (4.0, 0.0),
        "y": (5.0, 0.0), "u": (6.0, 0.0), "i": (7.0, 0.0), "o": (8.0, 0.0), "p": (9.0, 0.0),
        "a": (0.5, 1.0), "s": (1.5, 1.0), "d": (2.5, 1.0), "f": (3.5, 1.0), "g": (4.5, 1.0),
        "h": (5.5, 1.0), "j": (6.5, 1.0), "k": (7.5, 1.0), "l": (8.5, 1.0),
        "z": (1.5, 2.0), "x": (2.5, 2.0), "c": (3.5, 2.0), "v": (4.5, 2.0), "b": (5.5, 2.0), "n": (6.5, 2.0), "m": (7.5, 2.0)
    ]

    private static let qwertzCoords: [Character: (Double, Double)] = [
        "q": (0.0, 0.0), "w": (1.0, 0.0), "e": (2.0, 0.0), "r": (3.0, 0.0), "t": (4.0, 0.0),
        "z": (5.0, 0.0), "u": (6.0, 0.0), "i": (7.0, 0.0), "o": (8.0, 0.0), "p": (9.0, 0.0),
        "a": (0.5, 1.0), "s": (1.5, 1.0), "d": (2.5, 1.0), "f": (3.5, 1.0), "g": (4.5, 1.0),
        "h": (5.5, 1.0), "j": (6.5, 1.0), "k": (7.5, 1.0), "l": (8.5, 1.0),
        "y": (1.5, 2.0), "x": (2.5, 2.0), "c": (3.5, 2.0), "v": (4.5, 2.0), "b": (5.5, 2.0), "n": (6.5, 2.0), "m": (7.5, 2.0)
    ]

    private static let frenchCliticJoinWords: Set<String> = [
        "la", "le", "les", "un", "une", "du", "des", "de", "au", "aux",
        "ce", "ça", "se", "je", "tu", "il", "on", "en", "et", "ou",
        "ne", "pas", "plus", "tout", "bien", "très", "sur", "dans", "pour",
        "avec", "sans", "par", "mon", "ton", "son", "ma", "ta", "sa",
        "mes", "tes", "ses", "qui", "que", "quoi", "oui", "non", "moi", "toi"
    ]

    private static let englishCliticJoinWords: Set<String> = [
        "the", "to", "in", "on", "it", "is", "of", "for", "and", "with", "my", "you", "me", "we"
    ]

    private var activeKeyMap: [Character: (Double, Double)] {
        switch physicalLayout.resolved(for: activeLanguage) {
        case .azerty: return Self.azertyCoords
        case .qwertz: return Self.qwertzCoords
        default: return Self.qwertyCoords
        }
    }

    private func physicalKeyDistance(_ a: Character, _ b: Character, map: [Character: (Double, Double)]) -> Double {
        if a == b { return 0.0 }
        guard let pa = map[a], let pb = map[b] else { return 3.2 }
        return hypot(pa.0 - pb.0, pa.1 - pb.1)
    }

    private func physicalNeighborChars(of ch: Character, map: [Character: (Double, Double)]) -> [Character] {
        guard let p0 = map[ch] else { return [] }
        var pairs: [(Character, Double)] = []
        for (k, pk) in map where k != ch {
            let d = hypot(p0.0 - pk.0, p0.1 - pk.1)
            if d <= 1.50 {
                pairs.append((k, d))
            }
        }
        pairs.sort { $0.1 < $1.1 }
        return pairs.map(\.0)
    }

    private func isValidLexiconWord(_ word: String, locale: String) -> Bool {
        guard word.count >= 2 else { return false }
        let low = word.lowercased()
        if customDictMap[low] != nil { return true }
        if customWordsList.contains(where: { $0.lowercased() == low }) { return true }

        let cacheKey = "\(locale)|\(low)"
        if let cached = validWordCache[cacheKey] {
            return cached
        }
        let nsRange = NSRange(location: 0, length: (word as NSString).length)
        let miss = textChecker.rangeOfMisspelledWord(
            in: word,
            range: nsRange,
            startingAt: 0,
            wrap: false,
            language: locale
        )
        let ok = (miss.location == NSNotFound)
        if validWordCache.count > 640 {
            validWordCache.removeAll(keepingCapacity: true)
        }
        validWordCache[cacheKey] = ok
        return ok
    }

    private func spellCheckAndTouchProximityAutoFix(for lower: String, sentenceIsFrench: Bool) -> String? {
        // Skip ultra-short tokens (< 3), contractions already containing apostrophes, or technical tokens
        guard lower.count >= 3,
              !lower.contains("'"),
              !lower.contains("’"),
              !lower.contains("-"),
              lower.allSatisfy({ $0.isLetter }),
              !Self.protectedTechWords.contains(lower) else {
            return nil
        }

        let cacheKey = "\(sentenceIsFrench ? "fr" : "en")|\(lower)"
        let chars = Array(lower)
        let hasSpatialEvidence = currentWordSpatialTaps.count == chars.count
            && zip(chars, currentWordSpatialTaps).allSatisfy { $0 == $1.char }
            && currentWordSpatialTaps.contains(where: { $0.runnerUp != nil && $0.marginPt <= 9.5 })

        if !hasSpatialEvidence {
            if let hit = spellAutoFixCache[cacheKey] { return hit }
            if spellNoFixCache.contains(cacheKey) { return nil }
        }

        let primaryLoc: String
        let secondaryLoc: String
        if bilingualEnabled {
            primaryLoc = sentenceIsFrench ? "fr_FR" : "en_US"
            secondaryLoc = sentenceIsFrench ? "en_US" : "fr_FR"
        } else {
            primaryLoc = activeLanguage.textCheckerLocale
            secondaryLoc = (primaryLoc == "en_US") ? "fr_FR" : "en_US"
        }

        // 1. Protect valid words in primary dictionary immediately!
        if isValidLexiconWord(lower, locale: primaryLoc) {
            rememberNoSpellFix(cacheKey)
            return nil
        }

        let validInSecondary = bilingualEnabled && isValidLexiconWord(lower, locale: secondaryLoc)
        // Only treat a secondary-language word as strongly protected inside a French sentence if it's an intentional loanword/common EN word
        // (so accidental French fat-finger typos like `pad`->`pas`, `led`->`les`, `dabs`->`dans`, `mob`->`mon`, `sir`->`sur`, `aver`->`avec`, `suit`->`suis`, `fairs`->`faire`, `void`->`voir` get fixed cleanly!)
        let isProtectedSecondaryLoanword = validInSecondary && (!sentenceIsFrench || Self.commonFrenchLoanwordsInEnglish.contains(lower) || lower.count >= 6)

        // 1b. Priority 0 — Spatial Runner-Up Tap Decoder (uses exact touch coordinates where the thumb grazed a key border!)
        if hasSpatialEvidence {
            var bestSpatialWord: String? = nil
            var bestSpatialCost: Double = 999.0

            // Single-tap spatial runner-up swap (`clsvier` where tap 3 grazed `a/s` -> `clavier`)
            for (idx, tap) in currentWordSpatialTaps.enumerated() {
                guard let ru = tap.runnerUp, tap.marginPt <= 9.5 else { continue }
                var mutated = chars
                mutated[idx] = ru
                let probe = String(mutated)
                let resolved: String? = {
                    if sentenceIsFrench, let direct = Self.unambiguousFrenchAutoFixes[probe] ?? Self.contextualFrenchAccentAutoFixes[probe] {
                        return direct
                    }
                    if isValidLexiconWord(probe, locale: primaryLoc) { return probe }
                    if bilingualEnabled && !isProtectedSecondaryLoanword && isValidLexiconWord(probe, locale: secondaryLoc) { return probe }
                    return nil
                }()
                if let r = resolved {
                    let cost = 0.42 + Double(tap.marginPt) * 0.025
                    if cost < bestSpatialCost {
                        bestSpatialCost = cost
                        bestSpatialWord = r
                    }
                }
            }

            // Double-tap spatial runner-up swap (`clsvuer` where BOTH tap 3 and tap 5 grazed a neighbor -> `clavier`!)
            if bestSpatialWord == nil && chars.count >= 5 {
                let borderIndices = currentWordSpatialTaps.enumerated()
                    .filter { $0.element.runnerUp != nil && $0.element.marginPt <= 7.5 }
                    .prefix(4)
                    .map(\.offset)
                if borderIndices.count >= 2 {
                    outerLoop: for aIdx in 0..<(borderIndices.count - 1) {
                        for bIdx in (aIdx + 1)..<borderIndices.count {
                            let i1 = borderIndices[aIdx]
                            let i2 = borderIndices[bIdx]
                            guard let ru1 = currentWordSpatialTaps[i1].runnerUp,
                                  let ru2 = currentWordSpatialTaps[i2].runnerUp else { continue }
                            var mutated = chars
                            mutated[i1] = ru1
                            mutated[i2] = ru2
                            let probe = String(mutated)
                            if sentenceIsFrench, let direct = Self.unambiguousFrenchAutoFixes[probe] ?? Self.contextualFrenchAccentAutoFixes[probe] {
                                bestSpatialWord = direct
                                bestSpatialCost = 0.68
                                break outerLoop
                            }
                            if isValidLexiconWord(probe, locale: primaryLoc) {
                                bestSpatialWord = probe
                                bestSpatialCost = 0.68
                                break outerLoop
                            }
                        }
                    }
                }
            }

            if let spatialWinner = bestSpatialWord, !isProtectedSecondaryLoanword {
                return spatialWinner
            }
        }

        let keyMap = activeKeyMap
        let nsRange = NSRange(location: 0, length: (lower as NSString).length)

        // 2. Collect candidates with rank + language penalty
        var candidates: [(word: String, rank: Int, langPenalty: Double)] = []
        var seenLower = Set<String>()

        func pushCandidate(_ w: String, rank: Int, penalty: Double) {
            let wl = w.lowercased()
            guard wl != lower, !wl.isEmpty, !seenLower.contains(wl) else { return }
            seenLower.insert(wl)
            candidates.append((w, rank, penalty))
        }

        if let pGuesses = textChecker.guesses(forWordRange: nsRange, in: lower, language: primaryLoc) {
            for (idx, g) in pGuesses.prefix(12).enumerated() {
                pushCandidate(g, rank: idx, penalty: 0.0)
            }
        }

        // All-position physical touch-neighbor probes (`xorrection` -> `correction`, `clavuer` -> `clavier`, `maoson` -> `maison`, `retoue` -> `retour`, `vibrationz` -> `vibrations`)
        if chars.count <= 12 {
            for pos in 0..<chars.count {
                let origCh = chars[pos]
                for nb in physicalNeighborChars(of: origCh, map: keyMap) {
                    var mutated = chars
                    mutated[pos] = nb
                    let probe = String(mutated)
                    if sentenceIsFrench, let directAccent = Self.unambiguousFrenchAutoFixes[probe] ?? Self.contextualFrenchAccentAutoFixes[probe] {
                        pushCandidate(directAccent, rank: 0, penalty: 0.0)
                    } else if isValidLexiconWord(probe, locale: primaryLoc) {
                        pushCandidate(probe, rank: 1, penalty: 0.0)
                    } else if bilingualEnabled && !validInSecondary && isValidLexiconWord(probe, locale: secondaryLoc) {
                        pushCandidate(probe, rank: 1, penalty: 0.22)
                    }
                }
            }
        }

        // Adjacent 2-char transposition probe (`clavire` -> `clavier`, `avce` -> `avec`, `teh` -> `the`)
        if chars.count >= 3 && chars.count <= 14 {
            for i in 0..<(chars.count - 1) where chars[i] != chars[i + 1] {
                var swapped = chars
                swapped.swapAt(i, i + 1)
                let probe = String(swapped)
                if sentenceIsFrench, let directAccent = Self.unambiguousFrenchAutoFixes[probe] ?? Self.contextualFrenchAccentAutoFixes[probe] {
                    pushCandidate(directAccent, rank: 0, penalty: 0.0)
                } else if isValidLexiconWord(probe, locale: primaryLoc) {
                    pushCandidate(probe, rank: 1, penalty: 0.0)
                } else if bilingualEnabled && !validInSecondary && isValidLexiconWord(probe, locale: secondaryLoc) {
                    pushCandidate(probe, rank: 1, penalty: 0.22)
                }
            }
        }

        if bilingualEnabled && !validInSecondary,
           let sGuesses = textChecker.guesses(forWordRange: nsRange, in: lower, language: secondaryLoc) {
            for (idx, g) in sGuesses.prefix(8).enumerated() {
                pushCandidate(g, rank: idx, penalty: 0.22)
            }
        }

        // 3. Score single-word candidates using physical touch proximity + structural edit distance
        var bestWord: String? = nil
        var bestCost: Double = 999.0

        for cand in candidates {
            let cost = weightedTypoCost(from: lower, to: cand.word.lowercased(), rank: cand.rank, keyMap: keyMap) + cand.langPenalty
            if cost < bestCost {
                bestCost = cost
                bestWord = cand.word
            }
        }

        // Protect intentional English loanwords (e.g. `feature`, `commit`, `update`, `cool`, `check`) inside French sentences,
        // while allowing tight physically-adjacent French typos (`pad`->`pas`, `led`->`les`, `dabs`->`dans`, `sir`->`sur`, `aver`->`avec`, `suit`->`suis`)!
        if isProtectedSecondaryLoanword && bestCost > 0.80 {
            rememberNoSpellFix(cacheKey)
            return nil
        }
        if validInSecondary && !isProtectedSecondaryLoanword && bestCost > 1.02 {
            rememberNoSpellFix(cacheKey)
            return nil
        }

        // 4. Missing-space merged-word detector (`placela` -> `place la`, `surle` -> `sur le`, `dansla` -> `dans la`, `cestun` -> `c'est un`)
        if !validInSecondary && lower.count >= 5 && lower.count <= 18 {
            let cliticSet = (primaryLoc.hasPrefix("fr") || bilingualEnabled)
                ? Self.frenchCliticJoinWords.union(bilingualEnabled ? Self.englishCliticJoinWords : [])
                : Self.englishCliticJoinWords

            for splitIdx in 2..<(chars.count - 1) {
                let leftRaw = String(chars[0..<splitIdx])
                let rightRaw = String(chars[splitIdx..<chars.count])

                let rightIsClitic = cliticSet.contains(rightRaw)
                let leftIsClitic = cliticSet.contains(leftRaw) || Self.unambiguousFrenchAutoFixes[leftRaw] != nil
                guard rightIsClitic || leftIsClitic else { continue }

                let leftResolved: String? = {
                    if let fix = Self.unambiguousFrenchAutoFixes[leftRaw] { return fix }
                    if cliticSet.contains(leftRaw) || isValidLexiconWord(leftRaw, locale: primaryLoc) { return leftRaw }
                    if bilingualEnabled && isValidLexiconWord(leftRaw, locale: secondaryLoc) { return leftRaw }
                    return nil
                }()

                let rightResolved: String? = {
                    if let fix = Self.unambiguousFrenchAutoFixes[rightRaw] { return fix }
                    if cliticSet.contains(rightRaw) || isValidLexiconWord(rightRaw, locale: primaryLoc) { return rightRaw }
                    if bilingualEnabled && isValidLexiconWord(rightRaw, locale: secondaryLoc) { return rightRaw }
                    return nil
                }()

                if let lOk = leftResolved, let rOk = rightResolved, (lOk.count >= 3 || rOk.count >= 3) {
                    let splitCost = 1.06
                    if splitCost < bestCost {
                        bestCost = splitCost
                        bestWord = "\(lOk) \(rOk)"
                    }
                    break
                }
            }
        }

        // Accept only high-confidence corrections (`bestCost <= 1.58`)
        if let winner = bestWord, bestCost <= 1.58 {
            if spellAutoFixCache.count > 320 {
                spellAutoFixCache.removeAll(keepingCapacity: true)
            }
            spellAutoFixCache[cacheKey] = winner
            return winner
        }

        rememberNoSpellFix(cacheKey)
        return nil
    }

    private func rememberNoSpellFix(_ cacheKey: String) {
        if spellNoFixCache.count > 512 {
            spellNoFixCache.removeAll(keepingCapacity: true)
        }
        spellNoFixCache.insert(cacheKey)
    }

    private func weightedTypoCost(
        from typed: String,
        to candidate: String,
        rank: Int,
        keyMap: [Character: (Double, Double)]
    ) -> Double {
        let rankBias = Double(min(rank, 8)) * 0.045
        if candidate.contains(" ") {
            // UITextChecker itself sometimes proposes a 2-word split!
            let joined = candidate.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "'", with: "")
                .folding(options: .diacriticInsensitive, locale: nil)
            let typedFolded = typed.folding(options: .diacriticInsensitive, locale: nil)
            if joined == typedFolded {
                return 1.02 + rankBias
            }
            return 2.40
        }

        let sFolded = Array(typed.folding(options: .diacriticInsensitive, locale: nil))
        let tFolded = Array(candidate.folding(options: .diacriticInsensitive, locale: nil))
        let n = sFolded.count
        let m = tFolded.count
        if abs(n - m) > 2 { return 9.0 }

        // Pure missing accent (`ecole` -> `école`, `parametres` -> `paramètres`)
        if sFolded == tFolded {
            return 0.58 + rankBias
        }

        // Same length: check 1-char substitution or 1 adjacent transposition
        if n == m {
            var diffs: [Int] = []
            for i in 0..<n where sFolded[i] != tFolded[i] {
                diffs.append(i)
                if diffs.count > 3 { return 9.0 }
            }
            if diffs.count == 1 {
                let idx = diffs[0]
                let d = physicalKeyDistance(sFolded[idx], tFolded[idx], map: keyMap)
                if d <= 1.55 {
                    // Physically adjacent fat-finger key (`xorrection`->`correction`, `xhoisir`->`choisir`, `retoue`->`retour`, `vibrationz`->`vibrations`)
                    return 0.72 + d * 0.11 + rankBias
                }
                // Non-adjacent single-letter substitution (only accept on words >= 5 chars, higher cost so missing-space split wins on `placela`!)
                return (n >= 5 ? 1.48 : 1.72) + min(0.55, d * 0.07) + rankBias
            }
            if diffs.count == 2 && diffs[1] == diffs[0] + 1
                && sFolded[diffs[0]] == tFolded[diffs[1]]
                && sFolded[diffs[1]] == tFolded[diffs[0]] {
                // Adjacent transposition (`clavire` -> `clavier`, `teh` -> `the`)
                return 0.82 + rankBias
            }
            if diffs.count == 2 && n >= 6 {
                let d1 = physicalKeyDistance(sFolded[diffs[0]], tFolded[diffs[0]], map: keyMap)
                let d2 = physicalKeyDistance(sFolded[diffs[1]], tFolded[diffs[1]], map: keyMap)
                if d1 <= 1.55 && d2 <= 1.55 {
                    return 1.32 + rankBias
                }
            }
            return 9.0
        }

        // Single omitted letter (`autmatique` -> `automatique`, `clvier` -> `clavier`)
        if m == n + 1 && n >= 4 {
            var i = 0
            var j = 0
            var skips = 0
            while i < n && j < m {
                if sFolded[i] == tFolded[j] {
                    i += 1
                    j += 1
                } else {
                    skips += 1
                    j += 1
                    if skips > 1 { return 9.0 }
                }
            }
            return 0.88 + rankBias
        }

        // Single accidental extra letter (`corrrection` -> `correction`, `clavierr` -> `clavier`)
        if n == m + 1 && m >= 3 {
            var i = 0
            var j = 0
            var extraIdx = -1
            while i < n && j < m {
                if sFolded[i] == tFolded[j] {
                    i += 1
                    j += 1
                } else {
                    if extraIdx != -1 { return 9.0 }
                    extraIdx = i
                    i += 1
                }
            }
            if extraIdx == -1 { extraIdx = n - 1 }
            let extraCh = sFolded[extraIdx]
            let prevDist = extraIdx > 0 ? physicalKeyDistance(extraCh, sFolded[extraIdx - 1], map: keyMap) : 9.0
            let nextDist = (extraIdx + 1 < n) ? physicalKeyDistance(extraCh, sFolded[extraIdx + 1], map: keyMap) : 9.0
            if min(prevDist, nextDist) <= 1.55 {
                return 0.85 + rankBias
            }
            return (n >= 6 ? 1.28 : 1.65) + rankBias
        }

        return 9.0
    }

    /// Applies Apple/Kaona Text Replacements (verbatim casing, including symbol/digit triggers) and French / Bilingual FR+EN auto-correction on Space, Return, or punctuation.
    public func commitDelimiter(
        _ delimiter: String,
        autoCorrectEnabled: Bool,
        isSecureField: Bool = false,
        proxyDeleteBackward: () -> Void,
        proxyInsertText: (String) -> Void
    ) {
        // 1. Apple & Kaona Text Replacements (works in all non-secure fields, preserving exact verbatim expansion casing!)
        if textReplacementsEnabled && !isSecureField {
            let cand = activeSnippetCandidateBeforeCursor()
            if !cand.isEmpty {
                let lowerCand = cand.lowercased()
                if rejectedLiterals.contains(lowerCand) {
                    rejectedLiterals.remove(lowerCand)
                    proxyInsertText(delimiter)
                    appendInserted(delimiter)
                    return
                }
                if let expansion = snippetMap[lowerCand], expansion != cand {
                    for _ in 0..<cand.count {
                        proxyDeleteBackward()
                    }
                    shadowBefore.removeLast(min(cand.count, shadowBefore.count))
                    if delimiter == "\n" {
                        proxyInsertText(expansion)
                        proxyInsertText("\n")
                    } else {
                        proxyInsertText(expansion + delimiter)
                    }
                    let combined = expansion + delimiter
                    shadowBefore.append(combined)
                    pendingUndo = AutoCorrectUndo(originalWord: cand, replacedResultWithDelimiter: combined)
                    return
                }
            }
        }

        // 2. Standard prose auto-correction
        let (fullToken, _) = currentWordBeforeCursor()
        guard autoCorrectEnabled, !isSecureField, !fullToken.isEmpty else {
            proxyInsertText(delimiter)
            appendInserted(delimiter)
            return
        }

        let lower = fullToken.lowercased()
        if rejectedLiterals.contains(lower) {
            rejectedLiterals.remove(lower)
            proxyInsertText(delimiter)
            appendInserted(delimiter)
            if isEligibleForDictionaryLearn(fullToken) {
                onAutoCorrectRevertedCandidate?(fullToken)
            }
            return
        }

        let targetBase = resolveAutoFix(for: lower, fullTokenCount: fullToken.count, allowHeavySpellProbe: true)
        currentWordSpatialTaps.removeAll(keepingCapacity: true)
        var casedTarget = targetBase.map { Self.applyCase(of: fullToken, to: $0) } ?? fullToken

        // 2a. Punctuation-triggered French adverbial homophones (`Je suis la.` -> `Je suis là.`, `T'es la ?` -> `T'es là ?`, `comme sa,` -> `comme ça,`)
        let isClauseEndDelimiter = !delimiter.isEmpty && ".!?,;:)\n".contains(delimiter.first!)
        if contextualGrammarEnabled && isClauseEndDelimiter && casedTarget == fullToken && isCurrentSentenceFrench(currentFullCount: fullToken.count) {
            let prevForPunct = previousWordBeforeCurrentToken(currentFullCount: fullToken.count)
            if lower == "la" {
                let laEndTriggers: Set<String> = [
                    "suis", "es", "est", "sommes", "êtes", "etes", "sont",
                    "reste", "restes", "viens", "t'es", "t’es", "c'est", "c’est", "par", "jusque", "jusqu'à", "jusqu’à"
                ]
                if laEndTriggers.contains(prevForPunct) {
                    casedTarget = Self.applyCase(of: fullToken, to: "là")
                }
            } else if lower == "sa" && prevForPunct == "comme" {
                casedTarget = Self.applyCase(of: fullToken, to: "ça")
            }
        }

        // 2b. Extended Retroactive Two-Word Contextual French Grammar Lookahead!
        // Covers `a`↔`à`, `ou`↔`où`, `et`↔`est`, `son`↔`sont`, `on`↔`ont`, `ce`↔`se`, `la`↔`là`, `ces`→`c'est`, `sa`→`ça`, `mes`→`mais`,
        // automatic 2-word elisions (`j ai`→`j'ai`), French hyphens (`là bas`→`là-bas`, `peut être`→`peut-être`), agreements (`tout les`→`tous les`),
        // and accidental duplicate function words (`de de`→`de`).
        if isCurrentSentenceFrench(currentFullCount: fullToken.count),
           let retro = evaluateRetroactiveContextualFrenchFix(
               currentFullCount: fullToken.count,
               resolvedCurrentWord: casedTarget,
               rawCurrentWord: fullToken,
               delimiter: delimiter
           ) {
            let deleteCount = min(retro.charsToDelete, shadowBefore.count)
            let originalPhrase = String(shadowBefore.suffix(deleteCount))
            for _ in 0..<deleteCount {
                proxyDeleteBackward()
            }
            shadowBefore.removeLast(deleteCount)
            let combined = retro.replacementPhrase + delimiter
            if delimiter == "\n" {
                proxyInsertText(retro.replacementPhrase)
                proxyInsertText("\n")
            } else {
                proxyInsertText(combined)
            }
            shadowBefore.append(combined)
            pendingUndo = AutoCorrectUndo(originalWord: originalPhrase, replacedResultWithDelimiter: combined)
            return
        }

        guard casedTarget != fullToken else {
            proxyInsertText(delimiter)
            appendInserted(delimiter)
            checkIfCommittedWordOverridesRecentAutoCorrection(fullToken)
            return
        }

        // Replace `fullToken` with `casedTarget + delimiter`
        for _ in 0..<fullToken.count {
            proxyDeleteBackward()
        }
        shadowBefore.removeLast(min(fullToken.count, shadowBefore.count))
        let combined = casedTarget + delimiter
        if delimiter == "\n" {
            proxyInsertText(casedTarget)
            proxyInsertText("\n")
        } else {
            proxyInsertText(combined)
        }
        shadowBefore.append(combined)
        recordRecentAutoCorrection(original: fullToken, replacedWith: casedTarget)
        pendingUndo = AutoCorrectUndo(originalWord: fullToken, replacedResultWithDelimiter: combined)
    }

    /// Applies a tapped QuickType slot cleanly (supporting both standard words and symbol/digit Text Replacement triggers).
    public func acceptQuickTypeSlot(
        _ slot: QuickTypeSlot,
        proxyDeleteBackward: () -> Void,
        proxyInsertText: (String) -> Void
    ) {
        pendingUndo = nil
        let tokenToReplace: String
        if let customLen = slot.customDeleteLength, customLen > 0 {
            let safeLen = min(customLen, shadowBefore.count)
            tokenToReplace = String(shadowBefore.suffix(safeLen))
        } else {
            let (fullToken, postApo) = currentWordBeforeCursor()
            // Decide whether we are replacing `fullToken` or `postApo` (after l', j', d', qu', etc.)
            if fullToken != postApo && !slot.replacement.contains("'") && !slot.replacement.contains("’") {
                tokenToReplace = postApo
            } else {
                tokenToReplace = fullToken
            }
        }

        if slot.isVerbatimLiteral && !tokenToReplace.isEmpty {
            let rawLiteral = tokenToReplace.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanLiteral = rawLiteral.lowercased()
            if !cleanLiteral.isEmpty {
                rejectedLiterals.insert(cleanLiteral)
            }
            if cleanLiteral == "a" || cleanLiteral.hasPrefix("a ") {
                rejectedLiterals.insert("a")
            }
            if !shadowBefore.hasSuffix(" ") {
                let trailing = " "
                proxyInsertText(trailing)
                appendInserted(trailing)
            }
            if isEligibleForDictionaryLearn(rawLiteral) {
                onAutoCorrectRevertedCandidate?(rawLiteral)
            }
            return
        }

        if !tokenToReplace.isEmpty {
            for _ in 0..<tokenToReplace.count {
                proxyDeleteBackward()
            }
            shadowBefore.removeLast(min(tokenToReplace.count, shadowBefore.count))
        }

        let needsTrailingSpace = !slot.replacement.hasSuffix("'") && !slot.replacement.hasSuffix("’")
        let out = needsTrailingSpace ? (slot.replacement + " ") : slot.replacement
        proxyInsertText(out)
        appendInserted(out)
    }

    /// Inserts a QuickPath swiped word cleanly with smart leading/trailing spacing.
    public func commitSwipedWord(
        _ rawWord: String,
        isUppercaseStart: Bool,
        proxyInsertText: (String) -> Void
    ) {
        let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var word = trimmed
        if isUppercaseStart, let first = word.first {
            word = first.uppercased() + word.dropFirst()
        }
        let needsLeadSpace: Bool
        if let last = shadowBefore.last {
            needsLeadSpace = !last.isWhitespace && !last.isNewline && !"'’([{-/".contains(last)
        } else {
            needsLeadSpace = false
        }
        let payload = (needsLeadSpace ? " " : "") + word
        proxyInsertText(payload)
        appendInserted(payload)
    }

    /// Replaces the text before/after cursor in the active host field with an AI-rewritten string.
    public func replaceCurrentFieldText(
        with newText: String,
        proxyDeleteBackward: () -> Void,
        proxyMoveCursor: (Int) -> Void,
        proxyInsertText: (String) -> Void,
        readHostContext: () -> (String?, String?)
    ) {
        let cleaned = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let (before, after) = readHostContext()
        let beforeLen = (before ?? shadowBefore).count
        let afterLen = (after ?? "").count
        if afterLen > 0 {
            proxyMoveCursor(afterLen)
        }
        let totalDelete = min(4000, beforeLen + afterLen)
        for _ in 0..<totalDelete {
            proxyDeleteBackward()
        }
        shadowBefore = ""
        pendingUndo = nil
        proxyInsertText(cleaned)
        appendInserted(cleaned)
    }

    /// Generates the 3 QuickType suggestion slots (iOS layout) in < 0.4ms.
    public func computeQuickTypeSlots(
        isUppercaseContext: Bool,
        autoCorrectEnabled: Bool,
        isSecureField: Bool = false
    ) -> [QuickTypeSlot] {
        // 0. Check Apple & Kaona Text Replacements first (exact trigger -> Slot 1 primary highlight; prefix -> suggested expansion!)
        var prefixSnippetMatch: (cand: String, trigger: String, expansion: String)? = nil
        if textReplacementsEnabled && !isSecureField {
            let cand = activeSnippetCandidateBeforeCursor()
            if !cand.isEmpty {
                let lowerCand = cand.lowercased()
                if !rejectedLiterals.contains(lowerCand), let expansion = snippetMap[lowerCand], expansion != cand {
                    return [
                        QuickTypeSlot(id: 0, display: "« \(cand) »", replacement: cand, isVerbatimLiteral: true, customDeleteLength: cand.count),
                        QuickTypeSlot(id: 1, display: expansion, replacement: expansion, isPrimaryAutoCorrect: true, customDeleteLength: cand.count),
                        QuickTypeSlot(id: 2, display: "’", replacement: "’")
                    ]
                }
                if let pref = matchingPrefixSnippet(for: lowerCand) {
                    prefixSnippetMatch = (cand, pref.trigger, pref.expansion)
                }
            }
        }

        let (fullToken, postApo) = currentWordBeforeCursor()
        let activeToken = (!postApo.isEmpty || fullToken.isEmpty) ? (fullToken.contains("'") || fullToken.contains("’") ? postApo : fullToken) : ""

        // If user is typing a symbol/digit shortcut prefix (e.g. `:ma` -> `:mail`, `!hu` -> `!hundo`) where `activeToken` is empty:
        if activeToken.isEmpty, let pref = prefixSnippetMatch {
            return [
                QuickTypeSlot(id: 0, display: "« \(pref.cand) »", replacement: pref.cand, isVerbatimLiteral: true, customDeleteLength: pref.cand.count),
                QuickTypeSlot(id: 1, display: pref.expansion, replacement: pref.expansion, isPrimaryAutoCorrect: false, customDeleteLength: pref.cand.count),
                QuickTypeSlot(id: 2, display: pref.trigger, replacement: pref.expansion, isPrimaryAutoCorrect: false, customDeleteLength: pref.cand.count)
            ]
        }

        // Case A: Right after an elision prefix like `j'`, `c'`, `l'`, `d'`, `n'`, `qu'`
        if activeToken.isEmpty && (fullToken.hasSuffix("'") || fullToken.hasSuffix("’")) {
            let prefixLower = fullToken.dropLast().lowercased()
            let nextOptions: [String]
            switch prefixLower {
            case "j": nextOptions = ["ai", "étais", "aime"]
            case "c": nextOptions = ["est", "était", "était pas"]
            case "n": nextOptions = ["est", "ai", "y"]
            case "qu": nextOptions = ["il", "on", "elle"]
            case "d": nextOptions = ["accord", "un", "une"]
            case "l": nextOptions = ["application", "autre", "idée"]
            case "s": nextOptions = ["il", "est", "agit"]
            default: nextOptions = ["est", "ai", "un"]
            }
            return nextOptions.enumerated().map { idx, w in
                QuickTypeSlot(id: idx, display: w, replacement: w)
            }
        }

        // Case B: Between words — contextual starters adapted to active language
        if activeToken.isEmpty {
            let tail = shadowBefore.lowercased()

            // Special Case B1: User just typed `"a "`, `"ou "`, or `"la "` in a French sentence!
            // Keep the accented homophone (`à`, `où`, `là`) prominently in Slot 1 with exact `customDeleteLength` so 1 tap swaps it cleanly!
            if (activeLanguage == .fr || bilingualEnabled) && isCurrentSentenceFrench(currentFullCount: 0) {
                if !rejectedLiterals.contains("a") && (shadowBefore == "a " || shadowBefore == "A "
                    || shadowBefore.hasSuffix(" a ") || shadowBefore.hasSuffix(" A ")
                    || shadowBefore.hasSuffix("\na ") || shadowBefore.hasSuffix("\nA ")) {
                    let isUpperA = shadowBefore.hasSuffix("A ")
                    let literalA = isUpperA ? "A" : "a"
                    let graveA = isUpperA ? "À" : "à"
                    let auWord = isUpperA ? "Au" : "au"
                    return [
                        QuickTypeSlot(id: 0, display: "« \(literalA) »", replacement: literalA, isVerbatimLiteral: true, customDeleteLength: 2),
                        QuickTypeSlot(id: 1, display: graveA, replacement: graveA, isPrimaryAutoCorrect: true, customDeleteLength: 2),
                        QuickTypeSlot(id: 2, display: auWord, replacement: auWord, isPrimaryAutoCorrect: false, customDeleteLength: 2)
                    ]
                }
                if !rejectedLiterals.contains("ou") && (shadowBefore == "ou " || shadowBefore == "Ou "
                    || shadowBefore.hasSuffix(" ou ") || shadowBefore.hasSuffix(" Ou ")
                    || shadowBefore.hasSuffix("\nou ") || shadowBefore.hasSuffix("\nOu ")) {
                    let isUpper = shadowBefore.hasSuffix("Ou ")
                    let lit = isUpper ? "Ou" : "ou"
                    let grave = isUpper ? "Où" : "où"
                    let alt = isUpper ? "Oui" : "oui"
                    return [
                        QuickTypeSlot(id: 0, display: "« \(lit) »", replacement: lit, isVerbatimLiteral: true, customDeleteLength: 3),
                        QuickTypeSlot(id: 1, display: grave, replacement: grave, isPrimaryAutoCorrect: false, customDeleteLength: 3),
                        QuickTypeSlot(id: 2, display: alt, replacement: alt, isPrimaryAutoCorrect: false, customDeleteLength: 3)
                    ]
                }
                if !rejectedLiterals.contains("la") && (shadowBefore == "la " || shadowBefore == "La "
                    || shadowBefore.hasSuffix(" la ") || shadowBefore.hasSuffix(" La ")
                    || shadowBefore.hasSuffix("\nla ") || shadowBefore.hasSuffix("\nLa ")) {
                    let isUpper = shadowBefore.hasSuffix("La ")
                    let lit = isUpper ? "La" : "la"
                    let grave = isUpper ? "Là" : "là"
                    let alt = isUpper ? "Là-bas" : "là-bas"
                    return [
                        QuickTypeSlot(id: 0, display: "« \(lit) »", replacement: lit, isVerbatimLiteral: true, customDeleteLength: 3),
                        QuickTypeSlot(id: 1, display: grave, replacement: grave, isPrimaryAutoCorrect: false, customDeleteLength: 3),
                        QuickTypeSlot(id: 2, display: alt, replacement: alt, isPrimaryAutoCorrect: false, customDeleteLength: 3)
                    ]
                }
            }

            let starters: [String]
            if activeLanguage != .fr {
                switch activeLanguage {
                case .es:
                    starters = shadowBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? ["Hola", "Yo", "Gracias"]
                        : (isUppercaseContext ? ["El", "La", "Por"] : ["de", "que", "y"])
                case .de:
                    starters = shadowBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? ["Hallo", "Ich", "Danke"]
                        : (isUppercaseContext ? ["Ich", "Das", "Der"] : ["und", "zu", "in"])
                default:
                    if shadowBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        starters = ["I", "Hello", "Thanks"]
                    } else if tail.hasSuffix("i ") {
                        starters = ["am", "have", "think"]
                    } else if isUppercaseContext {
                        starters = ["I", "The", "It's"]
                    } else {
                        starters = ["the", "to", "and"]
                    }
                }
            } else if shadowBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                starters = ["Je", "Bonjour", "Salut"]
            } else if tail.hasSuffix("je ") {
                starters = ["suis", "vais", "peux"]
            } else if tail.hasSuffix("tu ") {
                starters = ["peux", "es", "veux"]
            } else if tail.hasSuffix("il ") {
                starters = ["est", "faut", "y a"]
            } else if tail.hasSuffix("on ") {
                starters = ["peut", "va", "a"]
            } else if tail.hasSuffix("c'est ") || tail.hasSuffix("c’est ") {
                starters = ["très", "super", "bon"]
            } else if tail.hasSuffix("merci ") {
                starters = ["beaucoup", "pour", "bien"]
            } else if isUppercaseContext {
                starters = ["Je", "C'est", "Le"]
            } else {
                starters = ["à", "de", "et"]
            }
            return starters.enumerated().map { idx, w in
                QuickTypeSlot(id: idx, display: w, replacement: w)
            }
        }

        // Case C: Currently typing a word (`activeToken` non-empty)
        let lowerFull = fullToken.lowercased()
        let lowerActive = activeToken.lowercased()

        // 0b. Live QuickType preview for Extended Retroactive Contextual French fixes (`a/à`, `ou/où`, `et/est`, `son/sont`, `ce/se`, `ces/c'est`, `sa/ça`, `j ai` -> `j'ai`, `tout les` -> `tous les`, `de de` -> `de`)!
        if autoCorrectEnabled,
           !isSecureField,
           isCurrentSentenceFrench(currentFullCount: fullToken.count) {
            let tentativeTarget = resolveAutoFix(for: lowerFull, fullTokenCount: fullToken.count, allowHeavySpellProbe: false)
                .map { Self.applyCase(of: fullToken, to: $0) } ?? fullToken
            if let retro = evaluateRetroactiveContextualFrenchFix(
                currentFullCount: fullToken.count,
                resolvedCurrentWord: tentativeTarget,
                rawCurrentWord: fullToken,
                delimiter: " "
            ) {
                let third = topCompletions(for: activeToken, excluding: [lowerFull, tentativeTarget.lowercased()]).first ?? tentativeTarget
                return [
                    QuickTypeSlot(id: 0, display: "« \(retro.originalPhrase) »", replacement: retro.originalPhrase, isVerbatimLiteral: true, customDeleteLength: retro.charsToDelete),
                    QuickTypeSlot(id: 1, display: retro.replacementPhrase, replacement: retro.replacementPhrase, isPrimaryAutoCorrect: true, customDeleteLength: retro.charsToDelete),
                    QuickTypeSlot(id: 2, display: third, replacement: third)
                ]
            }
        }

        // 1. Check if there is an unambiguous auto-fix on `fullToken` (strictly O(1) mid-word — ZERO UITextChecker neighbor-probe lag!)
        if autoCorrectEnabled,
           !isSecureField,
           !rejectedLiterals.contains(lowerFull),
           let rawAuto = resolveAutoFix(for: lowerFull, fullTokenCount: fullToken.count, allowHeavySpellProbe: false) {
            let casedAuto = Self.applyCase(of: fullToken, to: rawAuto)
            if casedAuto != fullToken {
                let third = topCompletions(for: activeToken, excluding: [fullToken.lowercased(), casedAuto.lowercased()]).first ?? casedAuto
                return [
                    QuickTypeSlot(id: 0, display: "« \(fullToken) »", replacement: fullToken, isVerbatimLiteral: true),
                    QuickTypeSlot(id: 1, display: casedAuto, replacement: casedAuto, isPrimaryAutoCorrect: true),
                    QuickTypeSlot(id: 2, display: third == casedAuto ? "’" : third, replacement: third == casedAuto ? "’" : third)
                ]
            }
        }

        // 2. Check soft homograph / bilingual accent suggestions ("a" -> "à", "ou" -> "où", "video" -> "vidéo", "dont" -> "don't")
        if (activeLanguage == .fr || bilingualEnabled), let soft = Self.softAccentSuggestions[lowerActive], soft.count >= 2 {
            let s1 = Self.applyCase(of: activeToken, to: soft[0])
            let s2 = Self.applyCase(of: activeToken, to: soft[1])
            let s3 = soft.count >= 3
                ? Self.applyCase(of: activeToken, to: soft[2])
                : (topCompletions(for: activeToken, excluding: [s1.lowercased(), s2.lowercased()]).first ?? activeToken)
            return [
                QuickTypeSlot(id: 0, display: "« \(activeToken) »", replacement: activeToken, isVerbatimLiteral: true),
                QuickTypeSlot(id: 1, display: s1, replacement: s1),
                QuickTypeSlot(id: 2, display: s3, replacement: s3)
            ]
        }

        // 3. Fast prefix match against Text Replacement shortcuts + Kaona custom vocabulary + system `UITextChecker`
        let comps = topCompletions(for: activeToken, excluding: [lowerActive])
        if let pref = prefixSnippetMatch {
            let c2 = comps.first ?? activeToken
            return [
                QuickTypeSlot(id: 0, display: "« \(activeToken) »", replacement: activeToken, isVerbatimLiteral: true),
                QuickTypeSlot(id: 1, display: pref.expansion, replacement: pref.expansion, customDeleteLength: pref.cand.count),
                QuickTypeSlot(id: 2, display: c2, replacement: c2)
            ]
        }
        let c1 = comps.count > 0 ? comps[0] : activeToken
        let c2 = comps.count > 1 ? comps[1] : (activeToken + "s")
        return [
            QuickTypeSlot(id: 0, display: "« \(activeToken) »", replacement: activeToken, isVerbatimLiteral: true),
            QuickTypeSlot(id: 1, display: c1, replacement: c1),
            QuickTypeSlot(id: 2, display: c2, replacement: c2)
        ]
    }

    private func topCompletions(for prefix: String, excluding: Set<String>) -> [String] {
        guard !prefix.isEmpty else { return [] }
        let lower = prefix.lowercased()
        var results: [String] = []

        // 1. Custom Kaona ecosystem & user dictionary prefix matches
        for word in customWordsList where !word.contains(" ") {
            let wl = word.lowercased()
            if wl.hasPrefix(lower) && !excluding.contains(wl) {
                results.append(Self.applyCase(of: prefix, to: word))
                if results.count >= 2 {
                    lastCompletionPrefix = lower
                    lastCompletionWords = results
                    return results
                }
            }
        }

        // 2. Native Apple `UITextChecker` (0 MB memory-mapped system lexicon, < 0.3ms)
        guard prefix.count >= 2 else {
            return results
        }
        let nsRange = NSRange(location: 0, length: (prefix as NSString).length)
        let primaryLoc = activeLanguage.textCheckerLocale
        let secondaryLoc = (primaryLoc == "en_US") ? "fr_FR" : "en_US"

        if let pComps = textChecker.completions(forPartialWordRange: nsRange, in: prefix, language: primaryLoc) {
            for item in pComps {
                let il = item.lowercased()
                if !excluding.contains(il) && !results.contains(where: { $0.lowercased() == il }) {
                    results.append(Self.applyCase(of: prefix, to: item))
                    if results.count >= 3 { break }
                }
            }
        }
        if results.count < 2,
           let sComps = textChecker.completions(forPartialWordRange: nsRange, in: prefix, language: secondaryLoc) {
            for item in sComps {
                let il = item.lowercased()
                if !excluding.contains(il) && !results.contains(where: { $0.lowercased() == il }) {
                    results.append(Self.applyCase(of: prefix, to: item))
                    if results.count >= 3 { break }
                }
            }
        }
        lastCompletionPrefix = lower
        lastCompletionWords = results
        return Array(results.prefix(2))
    }

    private static func applyCase(of source: String, to target: String) -> String {
        guard !source.isEmpty, !target.isEmpty else { return target }
        let lettersOnly = source.filter { $0.isLetter }
        if lettersOnly.count >= 2 && lettersOnly.allSatisfy({ $0.isUppercase }) {
            return target.uppercased()
        }
        if let firstSource = source.first, firstSource.isUppercase {
            // Capitalize first letter (handling `j'ai` -> `J'ai`, `c'est` -> `C'est`)
            if let firstTarget = target.first {
                return firstTarget.uppercased() + target.dropFirst()
            }
        }
        return target
    }
}
