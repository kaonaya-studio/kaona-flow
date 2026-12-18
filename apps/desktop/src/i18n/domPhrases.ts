import { SupportedLang } from "./languages";

// Maps exact trimmed French UI phrases in secondary studio tabs -> English (and key target languages).
// User content (.select-text, pre, code, textarea values) is strictly excluded.
const FR_TO_EN: Record<string, string> = {
  // Common buttons & actions
  "Ajouter": "Add",
  "Créer": "Create",
  "Enregistrer": "Save",
  "Annuler": "Cancel",
  "Personnaliser": "Customize",
  "Supprimer": "Delete",
  "Vider": "Clear",
  "Copier": "Copy",
  "Fermer": "Close",
  "Tous": "All",
  "Catégorie": "Category",
  "Applications :": "Applications:",
  "Toutes les autres applications (Profil par défaut)": "All other applications (Default profile)",
  "Enregistré & actif immédiatement !": "Saved & active immediately!",
  "Aucune note enregistrée.": "No notes saved yet.",
  "Titre de la note…": "Note title…",
  "Clique ici et déclenche ton raccourci pour dicter ta note vocale…": "Click here and press your shortcut to dictate a voice note…",

  // Dictionary & Snippets
  "Mot propre ou forme mal reconnue (ex: « Kona »)": "Custom word or misheard form (e.g. “Kona”)",
  "Ex: Kaona Flow, Kona, Synplant…": "E.g. Kaona Flow, Kona, Synplant…",
  "Remplacement forcé (optionnel, ex: « Kaona »)": "Forced replacement (optional, e.g. “Kaona”)",
  "Laisser vide si déjà bien orthographié": "Leave empty if already spelled properly",
  "Musique & MAO": "Music & Audio",
  "Vidéo & Photo": "Video & Photo",
  "Tech & Serveur": "Tech & Server",
  "Tech & Self-Hosted": "Tech & Self-Hosted",
  "Perso & PoGO": "Personal",
  "Appris / importés": "Learned / imported",
  "Expression vocale déclencheur": "Spoken trigger phrase",
  "Ex: mon adresse mail, lien kaona…": "E.g. my email address, calendar link…",
  "Texte développé à coller au curseur": "Expanded text pasted at cursor",
  "Ex: contact@exemple.fr": "E.g. hello@example.com",

  // Voice Clone & Voice Lounge & Conference
  "Créer un nouveau Clone Vocal Zero-Shot": "Create a New Zero-Shot Voice Clone",
  "GPU Local": "Local GPU",
  "Coller / Compacter un échange": "Paste / Compact Transcript",
  "Fermer l'import": "Close import",
  "Démarrer la conférence": "Start Conference",
  "Arrêter la conférence": "Stop Conference",

  // v2.4.0: Subtitle Auto-Dubbing, Hybrid Notes, Onboarding & Live Pill
  "Coller une transcription texte (format libre ou « Nom : texte »)": "Paste a raw text transcript (free format or 'Speaker: text')",
  "Notes hybrides (vos notes + citations de la transcription)": "Hybrid notes (your notes + transcript quotes)",
  "Notez vos points clés à la volée : l’IA garde votre structure et l’enrichit des citations exactes [MM:SS].": "Jot down your key points live: AI preserves your structure and enriches it with exact [MM:SS] speaker quotes.",
  "Sauvegarder": "Save",
  "Sauvegardé": "Saved",
  "Fusionner mes notes + IA": "Merge My Notes + AI",
  "Fusion IA…": "Merging…",
  "Synthèse Hybride Structurée (Vos notes + Verbatim)": "Structured Hybrid Summary (Your Notes + Verbatim)",
  "Aperçu des mots en temps réel dans la Pilule pendant la dictée (~0,9 s)": "Real-time live streaming words preview above the Pill while dictating (~0.9s)",
  "Votre prénom / nom affiché (Conférences & Signatures)": "Your display name (Meetings & Signatures)",
  "Revoir le guide de bienvenue": "Replay Welcome Guide",

  // Pill Appearance & Unified Dual-Bubble Studio
  "Studio d’apparence & Position des Bulles de Dictée": "Dictation Bubbles Appearance & Position Studio",
  "Personnalisez la pilule et sa bulle temps réel : elles se déplacent ensemble au clic-glisser où vous voulez.": "Customize the floating pill and its live streaming bubble: drag either bubble to move both together anywhere.",
  "Style par défaut": "Default Style",
  "Aperçu interactif en direct": "Live Interactive Preview",
  "On déplace les deux bulles ensemble": "Drag either bubble to move both",
  "avec correction en direct…": "with live self-correction…",
  "Corrigé": "Corrected",
  "Kaona Aurore": "Kaona Aurora",
  "Néon Cyan & Émeraude": "Neon Cyan & Emerald",
  "Ambre & Corail": "Amber & Coral",
  "Fuchsia & Violet": "Fuchsia & Violet",
  "Lavande Pure": "Pure Lavender",
  "Blanc Cristal": "Crystal Ice",
  "Menthe Studio": "Studio Mint",
  "Position à l’écran & Disposition des deux bulles": "Screen Anchor & Dual-Bubble Layout",
  "Bas Centre": "Bottom Center",
  "Haut Centre": "Top Center",
  "Bas Droite": "Bottom Right",
  "Bas Gauche": "Bottom Left",
  "Haut Droite": "Top Right",
  "Bulle live au-dessus": "Live Bubble Above",
  "2 bulles solidaires (texte en haut)": "2 linked bubbles (caption on top)",
  "Bulle live en dessous": "Live Bubble Below",
  "2 bulles solidaires (texte en bas)": "2 linked bubbles (caption underneath)",
  "Bulle unique fusionnée": "Single Merged Bubble",
  "Tout-en-un dans la même capsule": "All-in-one unified capsule",
  "Matière des bulles, Transparence & Flou (Blur)": "Bubble Material, Transparency & Blur",
  "Verre dépoli & reflets": "Frosted glass & highlights",
  "Translucide": "Translucent",
  "Ultra léger & aérien": "Sheer & lightweight",
  "Sombre Opaque": "Dark Solid",
  "Carbone OLED profond": "Deep OLED carbon",
  "Clair Givré": "Frosted Light",
  "Perle lumineuse": "Luminous pearl",
  "Opacité du fond": "Background Opacity",
  "Flou d’arrière-plan (Blur)": "Backdrop Blur",
  "Couleurs d’accent (1 ou 2 couleurs) & Halo lumineux (Glow)": "Accent Colors (1 or 2 Colors) & Glow",
  "Activer une 2ᵉ couleur d’accent (Dégradé)": "Enable 2nd Accent Color (Dual Gradient)",
  "Couleur d’accent 1": "Primary Accent",
  "Couleur d’accent 2": "Secondary Accent",
  "Halo lumineux (Glow)": "Outer Glow",
  "Aucun": "None",
  "Subtil": "Subtle",
  "Moyen": "Medium",
  "Intense": "Intense",
  "Éléments affichés ou masqués dans les bulles": "Show or Hide Bubble Elements",
  "Nom du logiciel cible dans la bulle de dictée": "Target Software Label in Dictation Bubble",
  "Nom du logiciel": "App Name",
  "Ex : Antigravity, Claude Code, Discord": "E.g. Antigravity, Claude Code, Discord",
  "Profil de style": "Style Profile",
  "Ex : Code & AI Agents, Messagerie": "E.g. Code & AI Agents, Messaging",
  "Masqué": "Hidden",
  "Aucun nom de logiciel ni profil": "Hide app & style name",
  "Afficher le logo Kaona": "Show Kaona Logo",
  "Afficher le nom de l’application": "Show Target App Name",
  "Afficher le chronomètre": "Show Live Timer",
  "Badge raccourci clavier (veille)": "Show Shortcut Badge (Idle)",
  "Bulle de texte en temps réel": "Live Streaming Text Bubble",
  "Auto-correction IA en direct": "Real-Time Live AI Self-Correction",
};

const EN_TO_MULTI: Partial<Record<SupportedLang, Record<string, string>>> = {
  es: {
    "Add": "Añadir", "Create": "Crear", "Save": "Guardar", "Cancel": "Cancelar",
    "Customize": "Personalizar", "Delete": "Eliminar", "Clear": "Limpiar", "Copy": "Copiar", "Close": "Cerrar", "All": "Todos",
    "Category": "Categoría", "Applications:": "Aplicaciones:", "No notes saved yet.": "Aún no hay notas guardadas.",
    "Note title…": "Título de la nota…", 
    
    "Start Conference": "Iniciar conferencia",
  },
  de: {
    "Add": "Hinzufügen", "Create": "Erstellen", "Save": "Speichern", "Cancel": "Abbrechen",
    "Customize": "Anpassen", "Delete": "Löschen", "Clear": "Leeren", "Copy": "Kopieren", "Close": "Schließen", "All": "Alle",
    "Category": "Kategorie", "Applications:": "Anwendungen:", "No notes saved yet.": "Noch keine Notizen gespeichert.",
    "Note title…": "Notiztitel…", 
    
    "Start Conference": "Konferenz starten",
  },
  ja: {
    "Add": "追加", "Create": "作成", "Save": "保存", "Cancel": "キャンセル",
    "Customize": "カスタマイズ", "Delete": "削除", "Clear": "クリア", "Copy": "コピー", "Close": "閉じる", "All": "すべて",
    "Category": "カテゴリ", "Applications:": "対象アプリ:", "No notes saved yet.": "保存されたノートはありません。",
    "Note title…": "ノートのタイトル…", 
    
    "Start Conference": "会議を開始",
  },
  zh: {
    "Add": "添加", "Create": "创建", "Save": "保存", "Cancel": "取消",
    "Customize": "自定义", "Delete": "删除", "Clear": "清空", "Copy": "复制", "Close": "关闭", "All": "全部",
    "Category": "分类", "Applications:": "应用：", "No notes saved yet.": "暂无保存的笔记。",
    "Note title…": "笔记标题…", 
    
    "Start Conference": "开始会议记录",
  },
};

export function translateStudioPhrase(raw: string, lang: SupportedLang): string | null {
  if (lang === "fr") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  const en = FR_TO_EN[trimmed];
  if (!en) return null;
  const target = lang === "en" ? en : EN_TO_MULTI[lang]?.[en] || en;
  const lead = raw.match(/^\s*/)?.[0] || "";
  const trail = raw.match(/\s*$/)?.[0] || "";
  return `${lead}${target}${trail}`;
}
