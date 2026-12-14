/* Kaona Sons 1.1.0 : les sons d'interface de la suite Kaona (1.1.0, 30 nov. 2026 : les types de sons, voir plus bas).
   Origine : la bibliotheque des sons du site Uppwind (public/js/uw-sons.js, 26 nov. 2026), reprise telle quelle pour
   les huit produits Kaona. Memes recettes, memes niveaux ; seuls les noms changent (ids anglais, ids francais en alias).

   Tous les sons sont fabriques dans le navigateur (Web Audio) : aucun fichier a charger, aucun droit a demander.
   Ils sont courts, doux et secs. Pour iOS / Android natifs : les memes sons en WAV 48 kHz (render-sons.mjs, sons-natifs/).

   Installation : copier ce fichier dans le depot (vendor/kaona-kit/1.3.0/kaona-sons.js), puis
     <script src="vendor/kaona-kit/1.3.0/kaona-sons.js"></script>      (script classique)
     ou   import './vendor/kaona-kit/1.3.0/kaona-sons.js';               (module, Vite, Electron : effet de bord)
   Usage :
     KaonaSons.jouer('click')                         le son, au volume general → true s'il part
     KaonaSons.jouer('notify', { volume: 0.6, pan: -0.2 })
     KaonaSons.liste()                                [{ id, fr, famille, nom, pour, survol }]
     KaonaSons.volume(0.8)   KaonaSons.couper(true)   (couper est retenu dans localStorage 'kaona:sons' = 'off' ;
                                                      couper() sans argument rend l'etat sans rien changer)
     KaonaSons.session('playback' | 'ambient' | '')   (iOS Safari 16.4+ : suivre ou non le bouton silencieux)
     KaonaSons.ecouter(document)                      branche data-kaona-son="click" (au clic) et
                                                      data-kaona-survol="hover" (au survol souris) ; rend « arreter »
     KaonaSons.etat()                                 'aucun' | 'running' | 'suspended' (le contexte audio)
   1.1.0, les types (d'apres Kaona Flow, apps/desktop/src/kaonaKit.ts, KAONA_SOUND_GROUPS) :
     KaonaSons.groupes()                              [{ id, sons: ['toggle-on', ...], coupe }] : les six types, dans l'ordre
                                                      hover, click, toggles, notify, feedback, windows ; chaque son est dans un type
     KaonaSons.groupeCoupe('hover')                   true si ce type est coupe
     KaonaSons.couperGroupe('hover', true)            coupe (ou rend, false) un type → son nouvel etat ; retenu dans
                                                      localStorage 'kaona:sons:off' = '["hover"]' (la cle de Flow) ;
                                                      sans second argument, comme couper() : dit seulement l'etat
     KaonaSons.groupeDe('toggle-on')                  'toggles' (le type d'un son, ids francais compris) ; null si inconnu
     KaonaSons.jouerBrut('toggle-on')                 comme jouer(), sans le filtre des types (l'interrupteur general compte
                                                      toujours) : les sons propres a une appli, reglables a part (la dictee de Flow)
     jouer() ne joue pas un son dont le type est coupe (→ false) : ecouter(), les toasts et les briques de KaonaMotion
     passent par lui, ils suivent donc les types sans rien changer. couperGroupe() accepte aussi des ids propres a
     l'appli (Flow : 'dict-start'...) : ils sont gardes dans la meme liste, jamais effaces, et ne filtrent rien ici.
     Un changement (couper, couperGroupe, ou un autre onglet) envoie l'evenement 'kaona-sons' sur globalThis
     (detail : { coupe, groupes }) : un bloc de reglages ouvert se remet a jour (kaona-sons-reglages.js).

   Ids : hover (grain), click (grain-double-lent), notify (perle-feutree), message (cloche), chime (carillon),
         done (valide), cancel (annule), error (refus), copy (copie), toggle-on (allume), toggle-off (eteint),
         open (ouvre), close (ferme), drop (goutte), shutter (declencheur).

   Sobre au repos : le contexte audio n'existe qu'au premier son (apres un geste), et il se rendort 4 s apres le dernier
   (aucun travail du processeur entre deux sons). Les sons de survol sont espaces d'au moins 45 ms (un balayage rapide
   ne mitraille pas). Une seule source de bruit, calculee une fois (generateur a graine : le meme son a chaque fois).
   Un compresseur doux en sortie, puis un gain final de 1.8 : jamais de crete. Chaque son finit a zero, en douceur.
   Limite : le navigateur ne laisse naitre le son qu'apres un geste de l'utilisateur ; une notification qui arrive avant
   tout clic peut rester muette (hors Electron / Tauri, qui le permettent). */
(function () {
    'use strict';
    const G = typeof globalThis !== 'undefined' ? globalThis : (typeof window !== 'undefined' ? window : this);
    if (G.KaonaSons) return;
    const VERSION = '1.1.0';
    let pret = 0, ctx = null, sortie = null, bruitBuf = null, cible = null, dodo = 0, vol = 0.8, coupe = false;
    let decalage = null;   // rendu hors ligne : decalage fixe dans le bruit (sinon au hasard, 0 a 0,6 s)
    const derniers = new Map();
    try { coupe = !!(G.localStorage && G.localStorage.getItem('kaona:sons') === 'off'); } catch (e) { /* pas de stockage */ }

    /* iOS : les sons Web Audio suivent le bouton silencieux du telephone (la session « ambient »). Une page d'ecoute peut
       demander « playback » ; une appli garde le comportement par defaut (un telephone en silencieux reste silencieux). */
    let session = '';
    function appliquerSession() {
        try { if (session && G.navigator && G.navigator.audioSession) G.navigator.audioSession.type = session; } catch (e) { /* rien */ }
    }

    // la sortie commune : gain general → compresseur doux → gain final 1.8 → haut-parleurs
    function chaine(c) {
        const comp = c.createDynamicsCompressor();
        comp.threshold.value = -14; comp.knee.value = 12; comp.ratio.value = 4; comp.attack.value = 0.002; comp.release.value = 0.12;
        const s = c.createGain();
        s.gain.value = vol;
        s.connect(comp);
        const gainFinal = c.createGain();
        gainFinal.gain.value = 1.8;
        comp.connect(gainFinal);
        gainFinal.connect(c.destination);
        return s;
    }
    // une seconde de bruit blanc, toujours la meme
    function bruitDe(c) {
        const n = c.sampleRate | 0, b = c.createBuffer(1, n, c.sampleRate), d = b.getChannelData(0);
        let s = 1234567;
        for (let i = 0; i < n; i++) { s = (s * 16807) % 2147483647; d[i] = s / 1073741823.5 - 1; }
        return b;
    }
    function contexte() {
        if (ctx) return ctx;
        const AC = G.AudioContext || G.webkitAudioContext;
        if (!AC) return null;
        appliquerSession();
        try { ctx = new AC({ latencyHint: 'interactive' }); } catch (e) { try { ctx = new AC(); } catch (e2) { return null; } }
        sortie = chaine(ctx);
        // iOS : un echantillon muet joue dans le geste qui cree le contexte le deverrouille pour de bon
        try { const b = ctx.createBuffer(1, 1, ctx.sampleRate), s0 = ctx.createBufferSource(); s0.buffer = b; s0.connect(ctx.destination); s0.start(0); } catch (e) { /* rien */ }
        bruitBuf = bruitDe(ctx);
        // (26 nov.) le compresseur part d'un gain nul et met ~0,15 s a s'ouvrir : le premier son l'attend (sinon 8 dB plus bas)
        pret = ctx.currentTime + 0.15;
        return ctx;
    }
    function reveiller() {
        if (ctx.state === 'suspended') ctx.resume().catch(() => {});
        clearTimeout(dodo);
        dodo = setTimeout(() => { if (ctx && ctx.state === 'running') ctx.suspend().catch(() => {}); }, 4000);
    }

    /* ── Les briques (Web Audio) ─────────────────────────────────────────────── */
    function vers(pan) {
        if (!pan || !ctx.createStereoPanner) return cible;
        const p = ctx.createStereoPanner();
        p.pan.value = Math.max(-1, Math.min(1, pan));
        p.connect(cible);
        return p;
    }
    // l'enveloppe : monte en a secondes jusqu'au pic, puis s'eteint (exponentielle) en d secondes, et finit a zero
    function env(g, t, pic, a, d) {
        const p = Math.max(0.0002, pic);
        g.gain.setValueAtTime(0, t);
        g.gain.linearRampToValueAtTime(p, t + a);
        g.gain.exponentialRampToValueAtTime(p * 0.001, t + a + d);
        g.gain.linearRampToValueAtTime(0, t + a + d + 0.025);
    }
    // du bruit filtre : le grain des declics, l'air des souffles
    function bruit(t, o) {
        const a = o.a || 0.001, f = o.f || 3000;
        const src = ctx.createBufferSource();
        src.buffer = bruitBuf;
        const fl = ctx.createBiquadFilter();
        fl.type = o.type || 'bandpass';
        fl.frequency.setValueAtTime(f, t);
        if (o.f2) fl.frequency.exponentialRampToValueAtTime(o.f2, t + a + o.dur);
        fl.Q.value = o.q || 1;
        const g = ctx.createGain();
        env(g, t, o.pic || 0.2, a, o.dur);
        src.connect(fl); fl.connect(g); g.connect(vers(o.pan));
        src.start(t, decalage == null ? Math.random() * 0.6 : decalage);
        src.stop(t + a + o.dur + 0.06);
    }
    // une note : le corps des clics, les gouttes, les petites melodies
    function ton(t, o) {
        const a = o.a || 0.002;
        const osc = ctx.createOscillator();
        osc.type = o.type || 'sine';
        osc.frequency.setValueAtTime(o.f, t);
        if (o.f2) osc.frequency.exponentialRampToValueAtTime(o.f2, t + (o.glisse || 0.03));
        const g = ctx.createGain();
        env(g, t, o.pic || 0.1, a, o.dur);
        osc.connect(g); g.connect(vers(o.pan));
        osc.start(t);
        osc.stop(t + a + o.dur + 0.06);
    }
    /* Les briques composees, ecrites sur bruit / ton seulement : render-sons.mjs (Node) les reprend telles quelles avec
       ses propres bruit / ton (_briques). */
    function composer(p) {
        const b = { bruit: p.bruit, ton: p.ton };
        // une cloche : des partiels inharmoniques qui s'eteignent d'autant plus vite qu'ils sont hauts
        b.cloche = (t, f, o) => {
            const dur = o.dur || 1, pic = o.pic || 0.1;
            [[1, 1, 1], [2.76, 0.3, 0.5], [5.4, 0.1, 0.28], [8.93, 0.04, 0.16]].forEach(([k, v, dd]) => {
                if (f * k < 16000) b.ton(t, { f: f * k, dur: dur * dd, pic: pic * v, a: 0.003, pan: o.pan });
            });
        };
        // une lame de marimba : la note, et le petit coup de maillet (son quatrieme partiel, tres court)
        b.lame = (t, f, o) => {
            b.ton(t, { f, dur: o.dur || 0.38, pic: o.pic || 0.1, a: 0.002, pan: o.pan });
            b.ton(t, { f: f * 3.93, dur: 0.035, pic: (o.pic || 0.1) * 0.35, a: 0.001, pan: o.pan });
        };
        return b;
    }
    const B = composer({ bruit, ton });

    /* ── Les sons (les recettes d'Uppwind, inchangees) ───────────────────────── */
    const SONS = [
        { id: 'hover', fr: 'grain', famille: 'Survol', nom: 'Grain', pour: 'Survol d\'une liste, d\'un bouton, d\'un menu : un grain par ligne', survol: true,
            j: (t, b) => { b.bruit(t, { dur: 0.007, type: 'highpass', f: 7500, q: 0.7, pic: 0.05 }); } },
        { id: 'click', fr: 'grain-double-lent', famille: 'Sélection', nom: 'Grain double lent', pour: 'Le clic : deux grains à l\'écart d\'un double-clic',
            j: (t, b) => { b.bruit(t, { dur: 0.007, type: 'highpass', f: 7500, q: 0.7, pic: 0.05 }); b.bruit(t + 0.12, { dur: 0.007, type: 'highpass', f: 7500, q: 0.7, pic: 0.05 }); } },
        { id: 'toggle-on', fr: 'allume', famille: 'Bascule', nom: 'Allume', pour: 'Un interrupteur qu\'on allume (réglages, dictée, enregistrement)',
            j: (t, b) => { b.bruit(t, { dur: 0.008, f: 3200, q: 2.5, pic: 0.16 }); b.ton(t + 0.012, { f: 880, f2: 1320, glisse: 0.04, dur: 0.07, pic: 0.05 }); } },
        { id: 'toggle-off', fr: 'eteint', famille: 'Bascule', nom: 'Éteint', pour: 'Le même interrupteur qu\'on éteint',
            j: (t, b) => { b.bruit(t, { dur: 0.008, f: 2600, q: 2.5, pic: 0.14 }); b.ton(t + 0.012, { f: 1320, f2: 820, glisse: 0.05, dur: 0.07, pic: 0.045 }); } },
        { id: 'open', fr: 'ouvre', famille: 'Fenêtres', nom: 'Ouvre', pour: 'Une fenêtre qui s\'ouvre, un panneau qui se déplie',
            j: (t, b) => { b.bruit(t, { dur: 0.15, f: 900, f2: 3800, q: 1.2, pic: 0.05, a: 0.04 }); b.ton(t + 0.02, { f: 660, f2: 990, glisse: 0.12, dur: 0.12, pic: 0.02, a: 0.03 }); } },
        { id: 'close', fr: 'ferme', famille: 'Fenêtres', nom: 'Ferme', pour: 'Une fenêtre qui se ferme, un panneau qui se replie',
            j: (t, b) => { b.bruit(t, { dur: 0.13, f: 3400, f2: 800, q: 1.2, pic: 0.045, a: 0.02 }); b.ton(t, { f: 990, f2: 620, glisse: 0.1, dur: 0.1, pic: 0.018, a: 0.02 }); } },
        { id: 'notify', fr: 'perle-feutree', niveau: 0.6, famille: 'Notification', nom: 'Perle feutrée', pour: 'Une notification : une seule note, ronde et voilée (la 5)',
            j: (t, b) => { b.ton(t, { f: 880, dur: 0.85, pic: 0.07, a: 0.01 }); b.ton(t, { f: 1760, dur: 0.2, pic: 0.008, a: 0.01 }); } },
        { id: 'message', fr: 'cloche', niveau: 0.7, famille: 'Notification', nom: 'Cloche', pour: 'Un message reçu : deux notes de cloche, douces et claires',
            j: (t, b) => { b.cloche(t, 1318.5, { dur: 1.0, pic: 0.1, pan: -0.12 }); b.cloche(t + 0.11, 1975.5, { dur: 1.2, pic: 0.08, pan: 0.12 }); } },
        { id: 'chime', fr: 'carillon', niveau: 0.7, famille: 'Notification', nom: 'Carillon', pour: 'Un message, un rappel : trois lames de marimba qui montent',
            j: (t, b) => { b.lame(t, 1046.5, { pic: 0.09, pan: -0.15 }); b.lame(t + 0.075, 1318.5, { pic: 0.08 }); b.lame(t + 0.15, 1568, { pic: 0.08, dur: 0.6, pan: 0.15 }); } },
        { id: 'drop', fr: 'goutte', niveau: 0.75, famille: 'Notification', nom: 'Goutte', pour: 'Un petit événement : un élément ajouté, une réaction, un fichier déposé',
            j: (t, b) => { b.ton(t, { f: 1500, f2: 650, glisse: 0.06, dur: 0.09, pic: 0.14 }); b.ton(t, { f: 3000, f2: 1300, glisse: 0.05, dur: 0.035, pic: 0.025 }); } },
        { id: 'done', fr: 'valide', famille: 'Retour', nom: 'Validé', pour: 'C\'est fait : enregistré, exporté, envoyé, terminé',
            j: (t, b) => { b.lame(t, 1046.5, { pic: 0.08, dur: 0.16 }); b.lame(t + 0.07, 1568, { pic: 0.08, dur: 0.32 }); } },
        { id: 'cancel', fr: 'annule', niveau: 0.8, famille: 'Retour', nom: 'Annulé', pour: 'On a annulé : deux lames qui redescendent, sans reproche',
            j: (t, b) => { b.lame(t, 784, { pic: 0.06, dur: 0.12 }); b.lame(t + 0.07, 587.3, { pic: 0.055, dur: 0.24 }); } },
        { id: 'error', fr: 'refus', famille: 'Retour', nom: 'Refus', pour: 'Ça n\'a pas marché : un champ refusé, une erreur',
            j: (t, b) => { b.ton(t, { f: 311, dur: 0.08, type: 'triangle', pic: 0.11 }); b.ton(t + 0.1, { f: 247, dur: 0.14, type: 'triangle', pic: 0.1 }); } },
        { id: 'copy', fr: 'copie', famille: 'Retour', nom: 'Copié', pour: 'Copié dans le presse-papiers, lien partagé',
            j: (t, b) => { b.ton(t, { f: 600, f2: 1400, glisse: 0.03, dur: 0.05, pic: 0.1 }); b.bruit(t, { dur: 0.006, f: 5000, q: 1.5, pic: 0.05 }); } },
        { id: 'shutter', fr: 'declencheur', niveau: 0.8, famille: 'Capture', nom: 'Déclencheur', pour: 'Une capture d\'écran, une photo : l\'obturateur qui s\'ouvre et se ferme',
            j: (t, b) => {
                b.bruit(t, { dur: 0.016, type: 'highpass', f: 4200, q: 0.7, pic: 0.08 });
                b.ton(t, { f: 180, f2: 130, glisse: 0.03, dur: 0.03, pic: 0.03 });
                b.bruit(t + 0.06, { dur: 0.022, type: 'highpass', f: 2800, q: 0.7, pic: 0.06 });
            } },
    ];
    const PAR_ID = new Map();
    SONS.forEach((s) => { PAR_ID.set(s.id, s); PAR_ID.set(s.fr, s); });
    // les ids s'ecrivent aussi avec leurs accents ou en majuscules (« Éteint », « perle-feutrée »)
    const norm = (id) => String(id == null ? '' : id).trim().toLowerCase().replace(/[éèêë]/g, 'e').replace(/[àâ]/g, 'a').replace(/\s+/g, '-');
    const trouver = (id) => PAR_ID.get(norm(id)) || null;

    /* ── Les types (1.1.0) : les memes que Kaona Flow, la meme cle, pour que ses reglages restent valables ──────── */
    const GROUPES = [
        { id: 'hover', sons: ['hover'] },
        { id: 'click', sons: ['click'] },
        { id: 'toggles', sons: ['toggle-on', 'toggle-off'] },
        { id: 'notify', sons: ['notify', 'message', 'chime'] },
        { id: 'feedback', sons: ['done', 'copy', 'cancel', 'error'] },
        { id: 'windows', sons: ['open', 'close', 'drop', 'shutter'] },
    ];
    const GROUPE_DU_SON = new Map();
    GROUPES.forEach((g) => g.sons.forEach((s) => GROUPE_DU_SON.set(s, g.id)));
    const CLE_TYPES = 'kaona:sons:off';
    /* La liste des types coupes est relue dans localStorage a chaque son (une lecture de quelques octets) : une autre
       fenetre, ou un ancien code d'appli qui ecrit la cle lui-meme (Flow avant 1.3.0), est suivi tout de suite. Le texte
       lu est garde avec sa liste : on ne refait le JSON.parse que s'il a change. Sans stockage : la liste en memoire. */
    let typesTexte = null, typesListe = [], typesMemoire = null;
    function typesCoupes() {
        if (typesMemoire) return typesMemoire;
        let brut = null;
        try { brut = G.localStorage ? G.localStorage.getItem(CLE_TYPES) : null; } catch (e) { return typesListe; }
        if (brut === typesTexte) return typesListe;
        typesTexte = brut;
        let l = [];
        try { const x = JSON.parse(brut || '[]'); if (Array.isArray(x)) l = x.filter((v) => typeof v === 'string'); } catch (e) { /* liste abimee : rien de coupe */ }
        typesListe = l;
        return l;
    }
    function ecrireTypes(l) {
        typesListe = l.slice();
        try {
            if (!G.localStorage) throw new Error('pas de stockage');
            if (l.length) G.localStorage.setItem(CLE_TYPES, JSON.stringify(l)); else G.localStorage.removeItem(CLE_TYPES);
            typesTexte = l.length ? JSON.stringify(l) : null;
            typesMemoire = null;
        } catch (e) { typesMemoire = typesListe; }
    }
    const groupeDe = (id) => { const s = trouver(id); return s ? GROUPE_DU_SON.get(s.id) || null : null; };
    const groupeCoupe = (id) => typesCoupes().includes(String(id));
    function couperGroupe(id, b) {
        id = String(id == null ? '' : id).trim();
        if (!id) return false;
        if (b === undefined) return groupeCoupe(id);   // sans argument : dit seulement l'etat (comme couper())
        const l = typesCoupes().filter((x) => x !== id);
        if (b) l.push(id);
        ecrireTypes(l);
        prevenir();
        return groupeCoupe(id);
    }
    // l'evenement 'kaona-sons' : un bloc de reglages ouvert se remet a jour (rien si la page n'a pas d'evenements)
    function prevenir() {
        try {
            if (typeof G.dispatchEvent === 'function' && typeof G.CustomEvent === 'function') {
                G.dispatchEvent(new G.CustomEvent('kaona-sons', { detail: { coupe, groupes: typesCoupes().slice() } }));
            }
        } catch (e) { /* rien */ }
    }
    // un autre onglet ou une autre fenetre de la meme appli change l'interrupteur general ou un type
    try {
        if (typeof G.addEventListener === 'function') {
            G.addEventListener('storage', (e) => {
                if (e.key !== 'kaona:sons' && e.key !== CLE_TYPES && e.key !== null) return;
                try { coupe = !!(G.localStorage && G.localStorage.getItem('kaona:sons') === 'off'); } catch (x) { /* rien */ }
                prevenir();
            });
        }
    } catch (e) { /* rien */ }

    // jouer : le son, sauf si tout est coupe ou si son type l'est (1.1.0) ; jouerBrut : sans le filtre des types
    function jouer(id, o) { return lancer(id, o, true); }
    function jouerBrut(id, o) { return lancer(id, o, false); }
    function lancer(id, o, filtrer) {
        o = o || {};
        const s = trouver(id);
        if (!s || coupe) return false;
        if (filtrer) { const l = typesCoupes(); if (l.length && l.includes(GROUPE_DU_SON.get(s.id))) return false; }
        const maintenant = (typeof performance !== 'undefined' ? performance.now() : Date.now());
        if (s.survol) {
            if (maintenant - (derniers.get('survol') || -1e9) < 45) return false;
            derniers.set('survol', maintenant);
        }
        if (!contexte()) return false;
        reveiller();
        try {
            const g = ctx.createGain();
            g.gain.value = (s.niveau || 1) * (o.volume == null ? 1 : Math.max(0, Math.min(1.5, +o.volume || 0)));
            const p = o.pan && ctx.createStereoPanner ? ctx.createStereoPanner() : null;
            if (p) { p.pan.value = Math.max(-1, Math.min(1, +o.pan || 0)); g.connect(p); p.connect(sortie); } else g.connect(sortie);
            cible = g;
            s.j(Math.max(ctx.currentTime + 0.005, pret), B);
            // les noeuds de ce son se defont quand il est fini (2 s couvrent le plus long)
            setTimeout(() => { try { g.disconnect(); if (p) p.disconnect(); } catch (e) { /* deja */ } }, 2000);
            return true;
        } catch (e) { return false; }
    }

    /* Le rendu hors ligne d'un son (OfflineAudioContext), au volume general : la meme chaine, un decalage fixe dans le
       bruit (0,3 s, comme render-sons.mjs). → Promise<AudioBuffer> stereo de 2 s. Pour comparer, ou fabriquer un fichier.
       Le compresseur de Chrome demarre a gain nul et remonte en un dixieme de seconde environ : un son joue des la
       naissance du contexte sort plus bas (jusqu'a -15 dB pour un grain). Le rendu laisse donc d'abord passer 0,5 s de
       silence (chauffe), puis rend le son tel qu'on l'entend ensuite ; le tampon rendu commence au son. */
    function rendre(id, o) {
        o = o || {};
        const s = trouver(id);
        const OAC = G.OfflineAudioContext || G.webkitOfflineAudioContext;
        if (!s || !OAC) return Promise.reject(new Error('KaonaSons: ' + (s ? 'OfflineAudioContext absent' : 'son inconnu ' + id)));
        const sr = o.sampleRate || 48000, chauffe = o.chauffe == null ? 0.5 : Math.max(0, +o.chauffe || 0);
        const long = Math.ceil(sr * (o.duree || 2)), d0 = Math.round(chauffe * sr);
        const hors = new OAC(2, d0 + long, sr);
        const avant = { ctx, sortie, bruitBuf, cible, decalage };
        try {
            ctx = hors;
            sortie = chaine(hors);
            bruitBuf = bruitDe(hors);
            const g = hors.createGain();
            g.gain.value = (s.niveau || 1) * (o.volume == null ? 1 : +o.volume);
            g.connect(sortie);
            cible = g;
            decalage = o.decalage == null ? 0.3 : +o.decalage;
            s.j(d0 / sr, B);
        } finally {
            ({ ctx, sortie, bruitBuf, cible, decalage } = avant);
        }
        return hors.startRendering().then((tout) => {
            if (!d0) return tout;
            const b = hors.createBuffer(2, long, sr);
            for (let c = 0; c < 2; c++) b.getChannelData(c).set(tout.getChannelData(c).subarray(d0, d0 + long));
            return b;
        });
    }

    // data-kaona-son="click" au clic, data-kaona-survol="hover" (ou vide) au survol a la souris ; delegue sur racine
    function ecouter(racine) {
        const r = racine || (G.document || null);
        if (!r || !r.addEventListener) return () => {};
        const clic = (e) => {
            const el = e.target && e.target.closest ? e.target.closest('[data-kaona-son]') : null;
            if (el && !el.disabled && el.getAttribute('aria-disabled') !== 'true') jouer(el.getAttribute('data-kaona-son') || 'click');
        };
        const survol = (e) => {
            if (e.pointerType && e.pointerType !== 'mouse') return;
            const el = e.target && e.target.closest ? e.target.closest('[data-kaona-survol]') : null;
            if (!el || (e.relatedTarget && el.contains(e.relatedTarget)) || el.disabled) return;
            jouer(el.getAttribute('data-kaona-survol') || 'hover');
        };
        r.addEventListener('click', clic);
        r.addEventListener('pointerover', survol);
        return () => { r.removeEventListener('click', clic); r.removeEventListener('pointerover', survol); };
    }

    G.KaonaSons = {
        version: VERSION,
        jouer,
        liste: () => SONS.map((s) => ({ id: s.id, fr: s.fr, famille: s.famille, nom: s.nom, pour: s.pour, survol: !!s.survol, groupe: GROUPE_DU_SON.get(s.id) })),
        volume: (v) => { if (typeof v === 'number') { vol = Math.max(0, Math.min(1, v)); if (sortie) sortie.gain.value = vol; } return vol; },
        couper: (b) => {
            if (b === undefined) return coupe;   // sans argument : dit seulement l'etat
            coupe = !!b;
            try { if (G.localStorage) { if (coupe) G.localStorage.setItem('kaona:sons', 'off'); else G.localStorage.removeItem('kaona:sons'); } } catch (e) { /* rien */ }
            prevenir();
            return coupe;
        },
        session: (t) => { session = t === 'playback' ? 'playback' : t === 'ambient' ? 'ambient' : ''; appliquerSession(); return session; },
        ecouter,
        etat: () => (ctx ? ctx.state : 'aucun'),
        // 1.1.0 : les types
        groupes: () => { const l = typesCoupes(); return GROUPES.map((g) => ({ id: g.id, sons: g.sons.slice(), coupe: l.includes(g.id) })); },
        groupeCoupe,
        couperGroupe,
        groupeDe,
        jouerBrut,
        /* Kaona Flow avant 1.3.0 (kaonaKit.ts, installSoundGroupFilter) pose son propre filtre sur jouer() sauf si ce
           drapeau existe : le kit filtre deja, et Flow ecraserait sinon jouerBrut par le jouer filtre (sa dictee suivrait
           alors les types). Avec le drapeau, son ancien code ne fait rien et ses sons de dictee passent par jouerBrut. */
        __groupFilter: true,
        // pour render-sons.mjs et les essais : les recettes, et les briques composees sur un bruit / ton donnes
        _recettes: () => SONS.map((s) => ({ id: s.id, fr: s.fr, niveau: s.niveau || 1, survol: !!s.survol, j: s.j })),
        _briques: composer,
        _rendre: rendre,
    };
})();
