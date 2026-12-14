/* Kaona Motion 1.3.0 : les petites animations d'interface de la suite Kaona (avec kaona-motion.css).
   Origine : les briques du site Uppwind (uw-swap.js, uw-ring.js, uw-notify.js, auth-fields.js, desk-menu.js, desk.js,
   26 nov. 2026 ; 1.1.0 : centrage toast/barre + KaonaMotion.select en verre depoli ; 1.2.0, 27 nov. : la vague 2, d'apres
   la bibliotheque des effets d'Uppwind, voir plus bas), sans rien d'Uppwind dedans : aucun texte (les textes viennent de
   l'appli, donc de son i18n), aucune couleur de marque imposee (des variables CSS), aucune dependance.

   1.3.0, 30 nov. 2026 : aucune brique nouvelle ici (les memes noms, les memes signatures que 1.2.0) ; le kit gagne les
   types de sons (kaona-sons.js 1.1.0) et le bloc de reglages des sons (kaona-sons-reglages.js, sa mise en page dans
   kaona-motion.css). Les briques qui sonnent passent par KaonaSons.jouer : elles suivent les types coupes.

   Installation : copier kaona-motion.js et kaona-motion.css dans vendor/kaona-kit/1.3.0/, puis
     <link rel="stylesheet" href="vendor/kaona-kit/1.3.0/kaona-motion.css">
     <script src="vendor/kaona-kit/1.3.0/kaona-motion.js"></script>   ou   import './vendor/kaona-kit/1.3.0/kaona-motion.js';
   Tout passe par globalThis.KaonaMotion :
     swap(el, texte, { html })        le titre qui change en passant par le flou (le nouveau texte est pose tout de suite)
     ring.create({ max, value, label, valueText, readOnly, onInput, onChange })
                                      l'anneau de graduations (minuteur, progression) → { el, value, set, lit, center, destroy }
     check({ draw, delay, className }) une coche SVG dessinee (jamais le caractere) ; drawCheck(svg) la retrace
     shake(el)                        la fenetre, l'icone ou le bouton qui « dit non » (secoue la tete, 420 ms)
     invalid(el) / valid(el, ms)      le champ refuse (tremble, bord rouge jusqu'a la prochaine saisie) / accepte (vert 1,4 s)
     flash(el, puis, evenement)       la commande de menu qui clignote deux fois (180 ms), puis puis()
     flip(items, changer, { duration }) une liste qui se reordonne : lire avant, changer, lire apres, glisser (translate)
     leave(el, puis)                  un element qui s'en va de cote en s'effacant (180 ms), puis puis() (le retirer)
     closeShrink(el, puis) / openGrow(el)  la fenetre qui retrecit en se fermant (200 ms) / qui grandit en s'ouvrant (220 ms)
     toast({ title, text, when, icon, actions, timeout, sound, onClose }) → { id, el, close() }
     toasts.configure({ label, closeLabel }) · toasts.close(id) · toasts.closeAll() · toasts.list() · toasts.silence(b)
     select.create({ options, value, placeholder, label, prefix, icon, align, maxHeight, className, onChange })
     select.enhance(selectEl, opts)   habille un <select> existant en menu verre depoli synchronise
     calm()                           true quand le mouvement est coupe (voir ci-dessous)
   1.2.0 (la vague 2) :
     bump(el) / counter(el, valeur, { hideZero })   la cible qui sursaute / le chiffre qui monte d'un cran (ou se degonfle)
     like(bouton, on, { target, counter, burst })   le coeur qui eclate (et file vers « Titres aimes ») ; like.icon()
     flyTo(source, cible, { arc, scale, onArrive }) une copie qui vole en arc jusqu'a la cible (file, playlist, corbeille)
     playPause(bouton, enLecture) ; playPause.icon(enLecture)   le triangle qui se separe en deux barres, et l'onde
     volume.create({ value, muted, label, onInput, onChange, onMute })   le volume : ondes, bulle, couper qui se vide
     hud.show({ value, icon, label })   le carre de verre a seize paves (volume, luminosite, exposition)
     pill(conteneur, actif)           la pastille qui glisse d'un onglet a l'autre (onglets, boutons segmentes)
     toggle.create({ checked, label, onChange }) / toggle.enhance(checkbox)   l'interrupteur qui s'etire comme une goutte
     themeRipple(origine, appliquer, { color, mode })   le theme (ou l'accent) qui s'ouvre en cercle depuis le bouton
     confirm(bouton, { work, label, doneLabel }) → { progress, done, fail, reset }   Save / Export / Send : reflet, coche
     cascade(liste, { stagger, key })  les elements qui arrivent l'un apres l'autre (resultats, menus, file)
     highlight(racine, requete) ; highlight.clear(racine)   le surligneur qui passe sur les mots trouves
     undoBar({ text, actionLabel, timeout, onUndo, onCommit })   la barre « Annuler » et son compte a rebours
     enterFolder(vue, changer, { from, back })   on entre dans le dossier (la vue grandit depuis lui) ; Retour : l'inverse
     slide(el, changer, { dir })       le contenu qui arrive du cote ou l'on va (pages, rubriques, morceau suivant)
     dissolve(el, puis, { mode })      supprimer : la mosaique qui se defait, la corbeille qui s'enfonce, la bulle qui eclate

   Garde-fous, partout : prefers-reduced-motion, html.kaona-calm, html.kaona-lite, html[data-perf="low"] (et un onglet
   cache) → le geste saute, le resultat s'affiche, les rappels (puis) partent tout de suite. Rien ne tourne au repos :
   aucune boucle requestAnimationFrame, aucun setInterval ; chaque animation finit seule. Seulement transform / opacity
   (et les proprietes translate / scale), un flou court sur un petit element (swap), et le trace de la coche
   (stroke-dashoffset, 320 ms, un tout petit SVG). Aucune lecture de mise en page pendant une animation (flip : une
   lecture avant, une apres). */
(function () {
    'use strict';
    const G = globalThis;
    if (G.KaonaMotion) return;
    const VERSION = '1.3.0';
    const D = G.document;
    if (!D || !D.documentElement) { G.KaonaMotion = { version: VERSION, calm: () => true }; return; }
    const html = D.documentElement;
    const reduit = G.matchMedia ? G.matchMedia('(prefers-reduced-motion: reduce)') : null;
    const calm = () => !!(reduit && reduit.matches) || html.classList.contains('kaona-calm') || html.classList.contains('kaona-lite')
        || html.dataset.perf === 'low' || typeof Element.prototype.animate !== 'function';
    // un element qu'on peut animer : mouvement permis, onglet visible, element affiche (une lecture, au debut du geste)
    const peut = (el) => !calm() && !D.hidden && !!el && el.isConnected && el.getClientRects().length > 0;
    const DOUX = 'cubic-bezier(0.22, 0.8, 0.22, 1)';
    const appeler = (f, ...a) => { if (typeof f === 'function') { try { return f(...a); } catch (e) { console.error('[KaonaMotion]', e); } } return undefined; };

    /* ── swap : le titre qui change en passant par le flou (d'apres uw-swap.js) ──────────────────────────
       L'ancien texte se brouille et monte, le nouveau sort du flou par-dessous (420 ms). Le NOUVEAU texte est pose tout
       de suite (un lecteur d'ecran, un test ne l'attendent jamais) ; l'ancien part dans une copie inerte, retiree a la fin.
       Rien n'anime sans mouvement, onglet cache, element invisible, ou sans texte avant. → true si le contenu a change. */
    const fantomes = new WeakMap();
    function swap(el, valeur, o) {
        if (!el) return false;
        const enHtml = !!(o && o.html);
        valeur = valeur == null ? '' : String(valeur);
        if ((enHtml ? el.innerHTML : el.textContent) === valeur) return false;
        const vieux = (el.textContent || '').trim();
        const anime = !!vieux && peut(el) && el.offsetParent !== null;
        let copie = null;
        if (anime) {
            const f = fantomes.get(el);
            if (f) f.remove();
            copie = el.cloneNode(true);
            copie.removeAttribute('id');
            copie.querySelectorAll('[id]').forEach((x) => x.removeAttribute('id'));
            for (const at of Array.from(copie.attributes)) { if (at.name.startsWith('data-')) copie.removeAttribute(at.name); }
            copie.setAttribute('aria-hidden', 'true');
            copie.inert = true;
            copie.tabIndex = -1;
            const st = copie.style;
            st.position = 'absolute'; st.left = el.offsetLeft + 'px'; st.top = el.offsetTop + 'px';
            st.width = el.offsetWidth + 'px'; st.height = el.offsetHeight + 'px';
            st.margin = '0'; st.pointerEvents = 'none'; st.zIndex = '1';
        }
        if (enHtml) el.innerHTML = valeur; else el.textContent = valeur;
        if (!anime) return true;
        el.after(copie);
        fantomes.set(el, copie);
        const a = copie.animate([
            { opacity: 1, filter: 'blur(0)', transform: 'translateY(0)' },
            { opacity: 0, filter: 'blur(6px)', transform: 'translateY(-0.45em)' },
        ], { duration: 336, easing: DOUX, fill: 'forwards' });
        a.onfinish = a.oncancel = () => { copie.remove(); if (fantomes.get(el) === copie) fantomes.delete(el); };
        el.animate([
            { opacity: 0, filter: 'blur(6px)', transform: 'translateY(0.45em)' },
            { opacity: 1, filter: 'blur(0)', transform: 'translateY(0)' },
        ], { duration: 420, easing: DOUX, delay: 60, fill: 'backwards' });
        return true;
    }

    /* ── ring : l'anneau de graduations (d'apres uw-ring.js) ─────────────────────────────────────────────
       max graduations en cercle ; celles d'avant la valeur s'allument et s'allongent (CSS : scaleY, transition 180 ms).
       On le tourne au doigt / a la souris, ou au clavier (role slider : fleches +-1, Page +-5, Debut / Fin). Le haut du
       cercle ne fait pas le tour. readOnly : une image (un compte a rebours, une progression), sans role ni focus. */
    const NS = 'http://www.w3.org/2000/svg';
    function ringCreate(opts) {
        const o = opts || {};
        const max = Math.max(1, Math.round(+o.max || 60));
        const lecture = !!o.readOnly;
        const borne = (v) => Math.max(0, Math.min(max, Math.round(v)));
        let val = borne(+o.value || 0), allume = val, glisse = false, prec = val;
        const el = D.createElement('div');
        el.className = 'kring' + (o.className ? ' ' + o.className : '') + (lecture ? ' is-ro' : '');
        const svg = D.createElementNS(NS, 'svg');
        svg.setAttribute('viewBox', '0 0 200 200');
        svg.setAttribute('aria-hidden', 'true');
        svg.setAttribute('focusable', 'false');
        const ticks = [];
        for (let k = 0; k < max; k++) {
            const g = D.createElementNS(NS, 'g');
            g.setAttribute('transform', `rotate(${(k * 360 / max).toFixed(3)} 100 100)`);
            const l = D.createElementNS(NS, 'line');
            l.setAttribute('x1', '100'); l.setAttribute('y1', '6'); l.setAttribute('x2', '100'); l.setAttribute('y2', '18');
            l.setAttribute('class', 'kring__k');
            g.appendChild(l); svg.appendChild(g); ticks.push(l);
        }
        el.appendChild(svg);
        const c = D.createElement('div'); c.className = 'kring__c';
        const cv = D.createElement('b'); cv.className = 'kring__v';
        const cs = D.createElement('span'); cs.className = 'kring__s'; cs.hidden = true;
        c.append(cv, cs); el.appendChild(c);
        if (!lecture) {
            el.tabIndex = 0;
            el.setAttribute('role', 'slider');
            el.setAttribute('aria-valuemin', '0');
            el.setAttribute('aria-valuemax', String(max));
            if (o.label) el.setAttribute('aria-label', String(o.label));
        } else el.setAttribute('aria-hidden', 'true');
        const peindre = () => { for (let k = 0; k < max; k++) ticks[k].classList.toggle('is-on', k < allume); };
        const aria = () => {
            if (lecture) return;
            el.setAttribute('aria-valuenow', String(val));
            el.setAttribute('aria-valuetext', typeof o.valueText === 'function' ? String(o.valueText(val)) : String(val));
        };
        function poser(v, dire) {
            const n = borne(v), change = n !== val;
            val = n; allume = n; peindre(); aria();
            if (dire && change) appeler(o.onInput, val);
            return change;
        }
        const fini = () => appeler(o.onChange, val);
        let centre = null;   // le centre de l'anneau, lu une fois au debut du geste
        function depuis(e) {
            const r = centre;
            const x = e.clientX - r.x, y = e.clientY - r.y;
            let a = Math.atan2(y, x) + Math.PI / 2;
            if (a < 0) a += Math.PI * 2;
            let v = Math.round(a / (Math.PI * 2) * max);
            if (v >= max) v = max;
            if (prec >= max * 0.75 && v <= max * 0.25) v = max;
            else if (prec <= max * 0.25 && v >= max * 0.75) v = 0;
            prec = v;
            poser(v, true);
        }
        function bas(e) {
            if (e.button != null && e.button !== 0) return;
            e.preventDefault();
            glisse = true; prec = val;
            const r = el.getBoundingClientRect();
            centre = { x: r.left + r.width / 2, y: r.top + r.height / 2 };
            el.classList.add('is-drag');
            try { el.setPointerCapture(e.pointerId); } catch (er) { /* rien */ }
            try { el.focus({ preventScroll: true, focusVisible: false }); } catch (er) { /* rien */ }
            depuis(e);
        }
        const bouge = (e) => { if (glisse) depuis(e); };
        const haut = () => { if (!glisse) return; glisse = false; el.classList.remove('is-drag'); fini(); };
        function touche(e) {
            const m = { ArrowUp: 1, ArrowRight: 1, ArrowDown: -1, ArrowLeft: -1, PageUp: 5, PageDown: -5 };
            let v = null;
            if (e.key in m) v = val + m[e.key];
            else if (e.key === 'Home') v = 0;
            else if (e.key === 'End') v = max;
            if (v == null) return;
            e.preventDefault(); e.stopPropagation();
            if (poser(v, true)) fini();
        }
        if (!lecture) {
            el.addEventListener('pointerdown', bas);
            el.addEventListener('pointermove', bouge);
            el.addEventListener('pointerup', haut);
            el.addEventListener('pointercancel', haut);
            el.addEventListener('lostpointercapture', haut);
            el.addEventListener('keydown', touche);
        }
        peindre(); aria();
        return {
            el,
            value: () => val,
            set(v) { if (!glisse) poser(v, false); },
            lit(n) { if (glisse) return; const k = borne(n); if (k === allume) return; allume = k; peindre(); },
            center(grand, petit) {
                const g = grand == null ? '' : String(grand), p = petit == null ? '' : String(petit);
                if (cv.textContent !== g) cv.textContent = g;
                if (cs.textContent !== p) cs.textContent = p;
                cs.hidden = !p;
            },
            dragging: () => glisse,
            destroy() { el.remove(); },
        };
    }

    /* ── check : la coche dessinee (jamais le caractere) ─────────────────────────────────────────────────
       Un SVG de 1em, de la couleur du texte, cache aux lecteurs d'ecran (l'etat se dit ailleurs : le texte, aria).
       draw : le trait se trace en 320 ms (stroke-dashoffset, sur ce tout petit SVG seulement). */
    function drawCheck(svg, o) {
        const p = svg && svg.querySelector ? svg.querySelector('path') : null;
        if (!p || calm() || D.hidden) return false;
        p.animate([{ strokeDashoffset: '1' }, { strokeDashoffset: '0' }],
            { duration: 320, delay: (o && o.delay) || 0, easing: 'cubic-bezier(0.65, 0, 0.35, 1)', fill: 'backwards' });
        return true;
    }
    function check(o) {
        o = o || {};
        const s = D.createElementNS(NS, 'svg');
        for (const [k, v] of [['class', 'kcheck' + (o.className ? ' ' + o.className : '')], ['viewBox', '0 0 24 24'], ['width', '1em'], ['height', '1em'],
            ['fill', 'none'], ['stroke', 'currentColor'], ['stroke-width', '2.4'], ['stroke-linecap', 'round'], ['stroke-linejoin', 'round'],
            ['aria-hidden', 'true'], ['focusable', 'false']]) s.setAttribute(k, v);
        const p = D.createElementNS(NS, 'path');
        p.setAttribute('d', 'm5.5 12.5 4.2 4.2 8.8-9.4');
        p.setAttribute('pathLength', '1');
        p.style.strokeDasharray = '1';
        s.append(p);
        if (o.draw !== false) drawCheck(s, o);
        return s;
    }

    /* ── shake, invalid, valid : dire non, dire oui (d'apres desk.js secouer et auth-fields.js) ───────────
       Le mouvement passe par la propriete translate ajoutee (composite: 'add') : ni le transform de l'element, ni sa
       position ne bougent. Sans mouvement : les couleurs seulement. */
    const tremble = (el, amp, ms) => {
        if (!peut(el)) return false;
        el.animate([{ translate: '0 0' }, { translate: -amp[0] + 'px 0' }, { translate: amp[1] + 'px 0' }, { translate: -amp[2] + 'px 0' }, { translate: amp[3] + 'px 0' }, { translate: '0 0' }],
            { duration: ms, easing: 'ease-out', composite: 'add' });
        return true;
    };
    const shake = (el) => tremble(el, [12, 10, 7, 4], 420);
    const vert = new WeakMap();
    function effacer(el) { el.removeAttribute('aria-invalid'); el.classList.remove('kaona-invalid', 'kaona-valid'); }
    function suivre(el) {
        if (el.dataset.kaonaSuivi) return;
        el.dataset.kaonaSuivi = '1';
        el.addEventListener(el.type === 'checkbox' || el.tagName === 'SELECT' ? 'change' : 'input', () => effacer(el));
    }
    function invalid(el) {
        if (!el) return false;
        clearTimeout(vert.get(el));
        el.classList.remove('kaona-valid');
        el.classList.add('kaona-invalid');
        el.setAttribute('aria-invalid', 'true');
        suivre(el);
        return tremble(el, [8, 7, 5, 3], 380);
    }
    function valid(el, ms) {
        if (!el) return;
        effacer(el); suivre(el);
        el.classList.add('kaona-valid');
        clearTimeout(vert.get(el));
        vert.set(el, setTimeout(() => el.classList.remove('kaona-valid'), ms || 1400));
    }

    /* ── flash : la commande choisie qui clignote (d'apres desk-menu.js) ─────────────────────────────────
       Comme sur un Mac : la ligne choisie clignote deux fois, tres vite (allumee, eteinte a 40, 80, 120, 160 ms), puis
       puis() part a 180 ms. Sans mouvement, ou un clic donne par un script (evenement.isTrusted faux) : tout de suite.
       Pendant le clignotement, un second choix sur la meme ligne est ignore. → true si elle a clignote. */
    const CLIGNE = [40, 80, 120, 160], CLIGNE_FIN = 180;
    function flash(el, puis, ev) {
        if (el && el.classList && el.classList.contains('kaona-flash')) return false;
        if (!el || !el.classList || calm() || D.hidden || (ev && ev.isTrusted === false)) { appeler(puis); return false; }
        el.classList.add('kaona-flash');
        CLIGNE.forEach((t, i) => setTimeout(() => el.classList.toggle('kaona-flash-off', i % 2 === 0), t));
        setTimeout(() => { el.classList.remove('kaona-flash', 'kaona-flash-off'); appeler(puis); }, CLIGNE_FIN);
        return true;
    }

    /* ── flip : la liste qui se reordonne en glissant ─────────────────────────────────────────────────────
       items : un conteneur (ses enfants), une liste d'elements, ou une fonction qui les rend. On lit leurs places, on
       appelle changer() (trier, inserer, retirer, changer la grille), on relit, et chacun glisse de l'ancienne place a la
       nouvelle (translate ajoute, 260 ms). Les nouveaux arrivent en fondu. Rien d'autre n'est lu pendant le mouvement.
       → ce que changer() rend. */
    function flip(items, changer, o) {
        o = o || {};
        const lister = () => (typeof items === 'function' ? Array.from(items() || [])
            : items instanceof Element ? Array.from(items.children) : Array.from(items || []));
        const anime = !calm() && !D.hidden;
        const avant = new Map();
        if (anime) for (const el of lister()) avant.set(el, el.getBoundingClientRect());
        const r = appeler(changer);
        if (!anime) return r;
        const dur = o.duration || 260, easing = o.easing || DOUX, pas = o.stagger || 0;
        const apres = lister().map((el) => [el, el.getBoundingClientRect()]);
        let k = 0;
        for (const [el, b] of apres) {
            if (!b.width && !b.height) continue;
            const a = avant.get(el);
            if (!a) {
                if (o.enter !== false) el.animate([{ opacity: 0, scale: '0.96' }, { opacity: 1, scale: '1' }], { duration: dur, easing, delay: k++ * pas, fill: 'backwards' });
                continue;
            }
            const dx = a.left - b.left, dy = a.top - b.top;
            if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5) continue;
            el.animate([{ translate: `${dx}px ${dy}px` }, { translate: '0 0' }], { duration: dur, easing, delay: k++ * pas, composite: 'add' });
        }
        return r;
    }
    // un element qui s'en va (une ligne supprimee) : il glisse de cote en s'effacant, puis puis() (le retirer, puis flip)
    function leave(el, puis, o) {
        if (!peut(el)) { appeler(puis); return false; }
        const dx = (o && o.dx) != null ? o.dx : -16;
        const a = el.animate([{ opacity: 1, translate: '0 0' }, { opacity: 0, translate: dx + 'px 0' }], { duration: 180, easing: 'ease-in', fill: 'forwards' });
        let fait = false;
        const fin = () => { if (fait) return; fait = true; appeler(puis); a.cancel(); };
        a.onfinish = fin;
        return true;
    }

    /* ── closeShrink / openGrow : la fenetre qui se ferme en douceur, et son contraire ───────────────────
       Par la propriete scale (le transform de la fenetre, sa position, ne bougent pas). Fermer : 1 → 0,92 et le fondu,
       200 ms, puis puis() (cacher ou retirer la fenetre). Ouvrir : 0,96 → 1, 220 ms. Sans mouvement : tout de suite. */
    function closeShrink(el, puis) {
        if (!peut(el)) { appeler(puis); return false; }
        const a = el.animate([{ opacity: 1, scale: '1' }, { opacity: 0, scale: '0.92' }], { duration: 200, easing: 'ease-in', fill: 'forwards' });
        let fait = false;
        a.onfinish = () => { if (fait) return; fait = true; appeler(puis); a.cancel(); };
        return true;
    }
    function openGrow(el) {
        if (!peut(el)) return false;
        el.animate([{ opacity: 0, scale: '0.96' }, { opacity: 1, scale: '1' }], { duration: 220, easing: 'cubic-bezier(0.2, 0.8, 0.2, 1)', fill: 'backwards' });
        return true;
    }

    /* ── toasts : la pile de notifications de verre (version compacte de uw-notify.js) ──────────────────
       En haut a droite (variables --kaona-toast-top / -right), la plus recente en haut, trois au plus (la plus ancienne
       s'en va). Deux ou trois : elles s'EMPILENT (les autres derriere, plus petites, leur bord seul) ; le survol ou le
       focus les deplie en liste, et tant que la pile est survolee aucun delai ne court. timeout : un fil fin en bas
       raccourcit jusqu'au depart (UNE animation CSS, arretee pendant l'attente). Echap ou la croix (en haut a droite)
       la ferme, un clic sur son texte fait sa premiere action, tiree vers la droite elle part. Elle ne prend jamais le
       focus : une region polie la dit au lecteur d'ecran. Les textes passent par textContent (jamais du HTML) et viennent
       de l'appli (son i18n). Ecran tactile, petit ecran, sans mouvement : la liste simple. */
    const T = { label: 'Notifications', closeLabel: 'Close', max: 3, silence: false };
    let pile = null, direP = null, n = 0, deplie = false, repliT = 0, dernierDehors = null, pret = false;
    const ouvertes = new Map();
    const tactile = G.matchMedia ? G.matchMedia('(hover: none)') : { matches: false };
    const empilable = () => !calm() && !tactile.matches && G.innerWidth > 480;
    function agencer() {
        if (!pile) return;
        const els = Array.from(pile.querySelectorAll('.ktoast:not(.is-leaving)'));
        const empile = empilable() && !deplie && els.length > 1;
        pile.classList.toggle('is-stacked', empile);
        if (!empile) {
            els.forEach((x) => { x.style.removeProperty('--kt-pile'); x.style.removeProperty('z-index'); x.classList.remove('is-behind'); });
            return;
        }
        const f = els[0], bas0 = f.offsetTop + f.offsetHeight;
        els.forEach((x, k) => {
            x.style.zIndex = String(10 - k);
            if (!k) { x.style.removeProperty('--kt-pile'); x.classList.remove('is-behind'); return; }
            const ty = bas0 + 8 * k - (x.offsetTop + x.offsetHeight);
            x.style.setProperty('--kt-pile', `translateY(${ty.toFixed(1)}px) scale(${(1 - 0.05 * k).toFixed(3)})`);
            x.classList.add('is-behind');
        });
    }
    function deplier() {
        clearTimeout(repliT); repliT = 0;
        if (deplie) return;
        deplie = true;
        for (const x of ouvertes.values()) x.suspendre();
        agencer();
    }
    function replier() {
        clearTimeout(repliT);
        repliT = setTimeout(() => {
            repliT = 0;
            if (pile && pile.contains(D.activeElement)) return;
            deplie = false;
            for (const x of ouvertes.values()) x.armer();
            agencer();
        }, 300);
    }
    function preparer() {
        if (pret) return;
        pret = true;
        G.addEventListener('resize', () => { if (ouvertes.size) agencer(); });
        D.addEventListener('focusin', (e) => {
            const t = e.target;
            if (t && t.closest && !t.closest('.ktoast-stack') && t !== D.body) dernierDehors = t;
        }, true);
    }
    function conteneur() {
        if (pile && pile.isConnected) return pile;
        preparer();
        pile = D.createElement('section');
        pile.className = 'ktoast-stack';
        pile.setAttribute('aria-label', T.label);
        pile.addEventListener('pointerover', () => deplier());
        pile.addEventListener('pointerout', (e) => { if (!e.relatedTarget || !pile.contains(e.relatedTarget)) replier(); });
        pile.addEventListener('focusin', () => deplier());
        pile.addEventListener('focusout', (e) => { if (!e.relatedTarget || !pile.contains(e.relatedTarget)) replier(); });
        glisserPourFermer(pile);
        direP = D.createElement('p');
        direP.className = 'ktoast-live';
        direP.setAttribute('aria-live', 'polite');
        direP.setAttribute('aria-atomic', 'true');
        pile.appendChild(direP);
        D.body.appendChild(pile);
        return pile;
    }
    // tiree vers la droite au-dela de 90 px (ou lancee vite), elle part ; en deca, elle revient
    function glisserPourFermer(p) {
        let g = null, sansClicJusqua = 0;
        p.addEventListener('pointerdown', (e) => {
            if (g || e.button !== 0 || e.target.closest('button')) return;
            const c = e.target.closest('.ktoast');
            if (!c || !c.classList.contains('is-on') || c.classList.contains('is-behind')) return;
            g = { c, id: e.pointerId, x0: e.clientX, y0: e.clientY, t0: performance.now(), dx: 0, pris: false };
        });
        p.addEventListener('pointermove', (e) => {
            if (!g || e.pointerId !== g.id) return;
            const dx = e.clientX - g.x0, dy = e.clientY - g.y0;
            if (!g.pris) {
                if (Math.abs(dy) > 10 && Math.abs(dy) > Math.abs(dx)) { g = null; return; }
                if (dx < 8) return;
                g.pris = true;
                try { g.c.setPointerCapture(e.pointerId); } catch (er) { /* rien */ }
                g.c.classList.add('is-swiping');
            }
            g.dx = Math.max(0, dx);
            g.c.style.translate = `${g.dx}px 0`;
            g.c.style.opacity = String(Math.max(0.25, 1 - g.dx / 320));
        });
        const finir = (e, annule) => {
            if (!g || e.pointerId !== g.id) return;
            const x = g; g = null;
            if (!x.pris) return;
            sansClicJusqua = performance.now() + 400;
            x.c.classList.remove('is-swiping');
            x.c.style.removeProperty('opacity');
            const vite = x.dx > 40 && x.dx / Math.max(1, performance.now() - x.t0) > 0.6;
            const o = ouvertes.get(x.c.dataset.id);
            if (!annule && (x.dx > 90 || vite) && o) { o.close('dismissed'); return; }
            x.c.style.removeProperty('translate');
            if (!calm() && x.dx > 1) x.c.animate([{ translate: `${x.dx}px 0` }, { translate: '0 0' }], { duration: 200, easing: 'ease-out' });
        };
        p.addEventListener('pointerup', (e) => finir(e, false));
        p.addEventListener('pointercancel', (e) => finir(e, true));
        p.addEventListener('click', (e) => {
            if (performance.now() > sansClicJusqua) return;
            sansClicJusqua = 0; e.preventDefault(); e.stopPropagation();
        }, true);
    }
    function dire(t) {
        if (!direP) return;
        direP.textContent = '';
        setTimeout(() => { if (direP) direP.textContent = t; }, 60);
    }
    const CROIX = '<svg viewBox="0 0 10 10" aria-hidden="true" focusable="false"><path d="M2.2 2.2l5.6 5.6M7.8 2.2 2.2 7.8"/></svg>';
    const RIEN = { id: null, el: null, close() {} };

    function toast(opts) {
        const o = opts || {};
        if (T.silence || !D.body) return RIEN;
        const id = String(o.id || ('kt' + (++n)));
        if (ouvertes.has(id)) ouvertes.get(id).close('replaced', true);
        const uid = 'ktoast-' + (++n);
        const titre = String(o.title || ''), texte = String(o.text || '');
        const actions = (Array.isArray(o.actions) ? o.actions : []).filter((x) => x && x.label).slice(0, 2);
        const el = D.createElement('div');
        el.className = 'ktoast';
        el.dataset.id = id;
        el.setAttribute('role', 'group');
        el.setAttribute('aria-labelledby', uid + '-t');
        if (texte) el.setAttribute('aria-describedby', uid + '-s');
        const main = D.createElement('div');
        main.className = 'ktoast__main' + (actions.length ? ' is-action' : '') + (o.icon instanceof Element ? ' has-icon' : '');
        if (o.icon instanceof Element) {
            const ic = D.createElement('span');
            ic.className = 'ktoast__ic';
            ic.appendChild(o.icon);
            main.appendChild(ic);
        }
        const txt = D.createElement('div'); txt.className = 'ktoast__txt';
        const haut = D.createElement('div'); haut.className = 'ktoast__top';
        const t = D.createElement('p'); t.className = 'ktoast__t'; t.id = uid + '-t'; t.textContent = titre;
        haut.appendChild(t);
        if (o.when) { const q = D.createElement('span'); q.className = 'ktoast__when'; q.textContent = String(o.when); haut.appendChild(q); }
        txt.appendChild(haut);
        if (texte) { const s = D.createElement('p'); s.className = 'ktoast__s'; s.id = uid + '-s'; s.textContent = texte; txt.appendChild(s); }
        main.appendChild(txt);
        el.appendChild(main);
        if (actions.length) {
            const acts = D.createElement('div'); acts.className = 'ktoast__acts';
            actions.forEach((a, i) => {
                const b = D.createElement('button');
                b.type = 'button';
                b.className = 'ktoast__btn' + (a.primary || i === 0 ? ' is-primary' : '');
                b.textContent = String(a.label);
                b.addEventListener('click', (e) => { e.stopPropagation(); faire(a); });
                acts.appendChild(b);
            });
            el.appendChild(acts);
        }
        const x = D.createElement('button');
        x.type = 'button';
        x.className = 'ktoast__x';
        x.setAttribute('aria-label', String(o.closeLabel || T.closeLabel));
        x.innerHTML = CROIX;
        el.appendChild(x);

        let avant = null;
        el.addEventListener('focusin', (e) => { if (!avant && e.relatedTarget && !el.contains(e.relatedTarget)) avant = e.relatedTarget; });
        let fermee = false, minuterie = 0, reste = Number(o.timeout) > 0 ? Number(o.timeout) : 0, depart = 0;
        let fil = null, part = 1, seg = reste;
        if (reste) {
            fil = D.createElement('i');
            fil.className = 'ktoast__time';
            fil.setAttribute('aria-hidden', 'true');
            el.appendChild(fil);
            el.classList.add('has-time', 'is-held');
        }
        function armer() {
            if (!reste || fermee || D.hidden || deplie) return;
            if (minuterie) suspendre();
            clearTimeout(minuterie); depart = Date.now(); minuterie = setTimeout(() => close('timeout'), reste);
            if (fil) {
                seg = reste;
                el.style.setProperty('--kt-k', part.toFixed(4));
                el.style.setProperty('--kt-ms', reste + 'ms');
                el.dataset.tour = el.dataset.tour === 'a' ? 'b' : 'a';
                el.classList.remove('is-held');
            }
        }
        function suspendre() {
            if (!minuterie) return;
            clearTimeout(minuterie); minuterie = 0;
            const r = Math.max(0, reste - (Date.now() - depart));
            if (fil) { part = Math.max(0, Math.min(1, part * r / Math.max(1, seg))); el.classList.add('is-held'); }
            reste = Math.max(1200, r);
        }
        const surVisibilite = () => { if (fermee) return; if (D.hidden) suspendre(); else if (!el.contains(D.activeElement)) armer(); };
        D.addEventListener('visibilitychange', surVisibilite);
        el.addEventListener('keydown', (e) => {
            if (e.key !== 'Escape' || e.defaultPrevented) return;
            e.preventDefault(); e.stopPropagation(); close('dismissed');
        });
        x.addEventListener('click', (e) => { e.stopPropagation(); close('dismissed'); });
        main.addEventListener('click', () => { if (actions.length) faire(actions[0]); });
        function faire(a) { close('action', true); appeler(a.run); }
        function close(raison, sansFocus) {
            if (fermee) return;
            fermee = true;
            clearTimeout(minuterie);
            D.removeEventListener('visibilitychange', surVisibilite);
            ouvertes.delete(id);
            const dedans = el.contains(D.activeElement);
            el.classList.remove('is-on');
            el.classList.add('is-leaving');
            agencer();
            setTimeout(() => {
                el.remove();
                if (!ouvertes.size) { deplie = false; clearTimeout(repliT); repliT = 0; }
                else if (deplie && pile && !pile.querySelector('.ktoast:hover') && !pile.contains(D.activeElement)) replier();
                agencer();
            }, calm() ? 0 : 260);
            if (dedans && !sansFocus) {
                const r = avant && avant.isConnected ? avant : dernierDehors && dernierDehors.isConnected ? dernierDehors : null;
                if (r && typeof r.focus === 'function') r.focus({ preventScroll: true });
                else try { D.activeElement.blur(); } catch (er) { /* rien */ }
            }
            appeler(o.onClose, raison || 'closed');
        }
        const p = conteneur();
        p.insertBefore(el, direP.nextSibling);
        const tous = Array.from(ouvertes.values());
        if (tous.length >= Math.max(1, T.max)) tous[0].close('replaced', true);
        ouvertes.set(id, { el, close, suspendre, armer });
        agencer();
        el.getBoundingClientRect();          // le style de depart est pris : la transition d'entree part de la
        el.classList.add('is-on');
        dire(texte ? `${titre}. ${texte}` : titre);
        armer();
        if (o.sound && G.KaonaSons) G.KaonaSons.jouer(o.sound === true ? 'notify' : o.sound);
        return { id, el, close: (r) => close(r || 'closed') };
    }
    const toasts = {
        configure(c) {
            c = c || {};
            if (c.label != null) { T.label = String(c.label); if (pile) pile.setAttribute('aria-label', T.label); }
            if (c.closeLabel != null) T.closeLabel = String(c.closeLabel);
            if (c.max != null) T.max = Math.max(1, Math.min(5, Math.round(+c.max) || 3));
            return { label: T.label, closeLabel: T.closeLabel, max: T.max };
        },
        close: (id) => { const x = ouvertes.get(String(id)); if (x) x.close('closed'); return !!x; },
        closeAll: () => { for (const x of Array.from(ouvertes.values())) x.close('closed'); },
        list: () => Array.from(ouvertes.keys()),
        // « Ne pas deranger » : plus rien ne s'affiche, et ce qui est la s'en va
        silence: (b) => { if (b != null) { T.silence = !!b; if (T.silence) toasts.closeAll(); } return T.silence; },
    };

    /* ── Le menu deroulant en verre depoli (KaonaMotion.select, 1.1.0) ──────────────────────── */
    const CHEV_SVG = '<svg class="kselect__chev" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="m4.2 6.2 3.8 3.8 3.8-3.8"/></svg>';
    let selectUid = 0;

    function normSelectOpts(list) {
        if (!Array.isArray(list)) return [];
        return list.map((item) => {
            if (typeof item === 'string' || typeof item === 'number') {
                return { value: String(item), label: String(item), sub: '', badge: '', disabled: false };
            }
            if (!item || typeof item !== 'object') return null;
            return {
                value: String(item.value == null ? '' : item.value),
                label: String(item.label == null ? (item.value == null ? '' : item.value) : item.label),
                sub: item.sub ? String(item.sub) : '',
                badge: item.badge ? String(item.badge) : '',
                disabled: !!item.disabled,
            };
        }).filter(Boolean);
    }

    function selectCreate(opts) {
        const o = Object.assign({}, opts || {});
        const uid = 'ksel-' + (++selectUid);
        const root = D.createElement('div');
        root.className = 'kselect' + (o.align === 'right' ? ' is-right' : '') + (o.className ? ' ' + o.className : '');
        if (Number(o.maxHeight) > 0) root.style.setProperty('--ks-max-h', Math.round(Number(o.maxHeight)) + 'px');

        const btn = D.createElement('button');
        btn.type = 'button';
        btn.className = 'kselect__btn';
        btn.setAttribute('aria-haspopup', 'listbox');
        btn.setAttribute('aria-expanded', 'false');
        btn.setAttribute('aria-controls', uid + '-list');
        if (o.label) btn.setAttribute('aria-label', String(o.label));
        if (o.disabled) btn.disabled = true;

        if (o.icon) {
            const ic = D.createElement('span');
            ic.className = 'kselect__ic';
            ic.setAttribute('aria-hidden', 'true');
            if (o.icon instanceof Element) ic.appendChild(o.icon);
            else ic.innerHTML = String(o.icon);
            btn.appendChild(ic);
        }
        let prefixEl = null;
        if (o.prefix) {
            prefixEl = D.createElement('span');
            prefixEl.className = 'kselect__prefix';
            prefixEl.textContent = String(o.prefix);
            btn.appendChild(prefixEl);
        }
        const valEl = D.createElement('span');
        valEl.className = 'kselect__val';
        btn.appendChild(valEl);
        btn.insertAdjacentHTML('beforeend', CHEV_SVG);

        const menu = D.createElement('div');
        menu.className = 'kselect__menu';
        menu.id = uid + '-list';
        menu.setAttribute('role', 'listbox');
        if (o.label) menu.setAttribute('aria-label', String(o.label));
        menu.hidden = true;

        root.append(btn, menu);

        let options = normSelectOpts(o.options);
        let curVal = o.value != null ? String(o.value) : (options[0] ? options[0].value : '');
        let isOpen = false;
        let closeTimer = 0;
        let optEls = [];
        let typeBuf = '';
        let typeTimer = 0;

        function renderButton() {
            const found = options.find((x) => x.value === curVal);
            valEl.textContent = found ? found.label : (o.placeholder ? String(o.placeholder) : '');
        }

        function renderMenu() {
            menu.textContent = '';
            optEls = [];
            options.forEach((item, idx) => {
                const ob = D.createElement('button');
                ob.type = 'button';
                ob.className = 'kselect__opt';
                ob.id = uid + '-opt-' + idx;
                ob.setAttribute('role', 'option');
                const selected = item.value === curVal;
                ob.setAttribute('aria-selected', selected ? 'true' : 'false');
                ob.dataset.value = item.value;
                if (item.disabled) ob.disabled = true;

                const main = D.createElement('span');
                main.className = 'kselect__opt-main';
                const lbl = D.createElement('span');
                lbl.className = 'kselect__opt-lbl';
                lbl.textContent = item.label;
                main.appendChild(lbl);
                if (item.sub) {
                    const sub = D.createElement('span');
                    sub.className = 'kselect__opt-sub';
                    sub.textContent = item.sub;
                    main.appendChild(sub);
                }

                const right = D.createElement('span');
                right.className = 'kselect__opt-right';
                if (item.badge) {
                    const b = D.createElement('span');
                    b.textContent = item.badge;
                    right.appendChild(b);
                }
                if (selected) right.appendChild(check({ draw: false }));

                ob.append(main, right);
                ob.addEventListener('pointerenter', (e) => {
                    if (e.pointerType === 'mouse' && !item.disabled && G.KaonaSons) G.KaonaSons.jouer('hover');
                });
                ob.addEventListener('click', (e) => {
                    e.stopPropagation();
                    if (item.disabled) return;
                    choose(item.value, true);
                    close(true);
                });
                menu.appendChild(ob);
                optEls.push(ob);
            });
        }

        function setValue(val, fire) {
            const next = String(val == null ? '' : val);
            const changed = next !== curVal;
            curVal = next;
            renderButton();
            renderMenu();
            if (fire && changed) appeler(o.onChange, curVal, options.find((x) => x.value === curVal) || null);
        }

        function choose(val, user) {
            const next = String(val == null ? '' : val);
            const changed = next !== curVal;
            curVal = next;
            renderButton();
            renderMenu();
            if (user && G.KaonaSons) G.KaonaSons.jouer('click');
            if (changed) appeler(o.onChange, curVal, options.find((x) => x.value === curVal) || null);
        }

        function setOptions(nextOpts, nextVal) {
            options = normSelectOpts(nextOpts);
            if (nextVal !== undefined) curVal = String(nextVal == null ? '' : nextVal);
            else if (!options.some((x) => x.value === curVal) && options[0]) curVal = options[0].value;
            renderButton();
            renderMenu();
        }

        function focusIdx(idx) {
            const enabled = optEls.filter((el) => !el.disabled);
            if (!enabled.length) return;
            const target = enabled[((idx % enabled.length) + enabled.length) % enabled.length];
            if (target) target.focus({ preventScroll: false });
        }

        function open() {
            if (isOpen || btn.disabled) return;
            clearTimeout(closeTimer);
            isOpen = true;
            root.classList.remove('is-up');
            if (o.align !== 'right') root.classList.remove('is-right');
            menu.hidden = false;
            // Une seule lecture geometrique avant l'entree pour basculer vers le haut/gauche si besoin
            const r = btn.getBoundingClientRect();
            const vh = G.innerHeight || D.documentElement.clientHeight || 800;
            const vw = G.innerWidth || D.documentElement.clientWidth || 1200;
            const mh = Math.min(Number(o.maxHeight) || 280, menu.scrollHeight + 12 || 240);
            if (r.bottom + mh > vh - 12 && r.top > mh) root.classList.add('is-up');
            if (o.align !== 'right' && r.left + 210 > vw - 12) root.classList.add('is-right');
            menu.getBoundingClientRect();
            root.classList.add('is-open');
            btn.setAttribute('aria-expanded', 'true');
            if (G.KaonaSons) G.KaonaSons.jouer('click');
            const selIdx = optEls.findIndex((el) => el.getAttribute('aria-selected') === 'true' && !el.disabled);
            const firstIdx = optEls.findIndex((el) => !el.disabled);
            const focusTarget = optEls[selIdx >= 0 ? selIdx : firstIdx];
            if (focusTarget) focusTarget.focus({ preventScroll: true });
        }

        function close(restoreFocus) {
            if (!isOpen) return;
            isOpen = false;
            root.classList.remove('is-open');
            btn.setAttribute('aria-expanded', 'false');
            clearTimeout(closeTimer);
            closeTimer = setTimeout(() => { if (!isOpen) menu.hidden = true; }, calm() ? 0 : 160);
            if (restoreFocus && btn.isConnected) btn.focus({ preventScroll: true });
        }

        function toggle() { if (isOpen) close(false); else open(); }

        const onDocDown = (e) => { if (isOpen && !root.contains(e.target)) close(false); };
        const onDocKey = (e) => {
            if (!isOpen) return;
            if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(true); }
            else if (e.key === 'Tab') { close(false); }
        };

        btn.addEventListener('click', (e) => { e.stopPropagation(); toggle(); });
        btn.addEventListener('keydown', (e) => {
            if (e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === ' ' || e.key === 'Enter') {
                e.preventDefault();
                open();
            }
        });
        menu.addEventListener('keydown', (e) => {
            const enabled = optEls.filter((el) => !el.disabled);
            if (!enabled.length) return;
            const cur = enabled.indexOf(D.activeElement);
            if (e.key === 'ArrowDown') {
                e.preventDefault();
                enabled[(cur + 1 + enabled.length) % enabled.length].focus();
            } else if (e.key === 'ArrowUp') {
                e.preventDefault();
                enabled[(cur - 1 + enabled.length) % enabled.length].focus();
            } else if (e.key === 'Home') {
                e.preventDefault();
                focusIdx(0);
            } else if (e.key === 'End') {
                e.preventDefault();
                focusIdx(enabled.length - 1);
            } else if (e.key.length === 1 && !e.ctrlKey && !e.metaKey && !e.altKey) {
                clearTimeout(typeTimer);
                typeBuf += e.key.toLowerCase();
                typeTimer = setTimeout(() => { typeBuf = ''; }, 550);
                const hit = enabled.find((el) => (el.textContent || '').trim().toLowerCase().startsWith(typeBuf));
                if (hit) hit.focus();
            }
        });

        D.addEventListener('pointerdown', onDocDown);
        D.addEventListener('keydown', onDocKey);
        renderButton();
        renderMenu();

        return {
            el: root,
            open,
            close: () => close(false),
            toggle,
            getValue: () => curVal,
            setValue: (v) => setValue(v, false),
            setOptions,
            destroy() {
                clearTimeout(closeTimer);
                clearTimeout(typeTimer);
                D.removeEventListener('pointerdown', onDocDown);
                D.removeEventListener('keydown', onDocKey);
                root.remove();
            },
        };
    }

    function selectEnhance(selectEl, opts) {
        if (!selectEl || selectEl.nodeName !== 'SELECT') return null;
        if (selectEl._kselect) { selectEl._kselect.refresh(); return selectEl._kselect; }
        const o = Object.assign({}, opts || {});
        const readOpts = () => Array.from(selectEl.options || []).map((op) => ({
            value: op.value,
            label: op.textContent || op.label || op.value,
            disabled: !!op.disabled,
        }));
        const label = o.label || selectEl.getAttribute('aria-label') || '';
        const inst = selectCreate({
            options: readOpts(),
            value: selectEl.value,
            label,
            prefix: o.prefix,
            icon: o.icon,
            align: o.align,
            maxHeight: o.maxHeight,
            className: o.className,
            disabled: selectEl.disabled,
            onChange(val, item) {
                if (selectEl.value !== val) {
                    selectEl.value = val;
                    selectEl.dispatchEvent(new Event('change', { bubbles: true }));
                }
                appeler(o.onChange, val, item);
            },
        });
        selectEl.classList.add('kselect-native-sr');
        selectEl.setAttribute('aria-hidden', 'true');
        selectEl.tabIndex = -1;
        selectEl.insertAdjacentElement('afterend', inst.el);
        const onNativeChange = () => { inst.setValue(selectEl.value); };
        selectEl.addEventListener('change', onNativeChange);
        const api = Object.assign({}, inst, {
            refresh() { inst.setOptions(readOpts(), selectEl.value); },
            destroy() {
                selectEl.removeEventListener('change', onNativeChange);
                selectEl.classList.remove('kselect-native-sr');
                selectEl.removeAttribute('aria-hidden');
                selectEl.removeAttribute('tabindex');
                delete selectEl._kselect;
                inst.destroy();
            },
        });
        selectEl._kselect = api;
        return api;
    }

    /* ══ 1.2.0 : la vague 2 (27 nov. 2026) ═════════════════════════════════════════════════════════════
       Les memes regles que plus haut : l'etat final est pose TOUT DE SUITE (valeur, aria, classe, rappel), le mouvement ne
       fait que partir de l'ancien aspect ; transform / opacity (et translate / scale / rotate) seulement ; chaque animation
       finit seule et ne reste pas accrochee (jamais de fill: 'forwards' qui dure : la fin est posee, puis l'animation est
       annulee) ; sans mouvement, le resultat direct et les rappels tout de suite. Les sons : seulement si l'appli les
       demande (o.sound : true → le son conseille de la brique, ou un id de KaonaSons). */
    const RESSORT = 'cubic-bezier(0.3, 1.5, 0.5, 1)';     // le petit rebond (compteur)
    const GLISSE = 'cubic-bezier(0.3, 1.25, 0.5, 1)';     // glisse et depasse d'un rien (pastille)
    const ARC = 'cubic-bezier(0.45, 0, 0.35, 1)';         // le vol en arc
    const rtl = () => (html.getAttribute('dir') || '').toLowerCase() === 'rtl';
    const borne01 = (v) => { v = +v; return v > 0 ? (v < 1 ? v : 1) : 0; };
    function sonner(o, defaut) {
        const s = o && o.sound;
        if (!s || !G.KaonaSons) return;
        try { G.KaonaSons.jouer(s === true ? defaut : String(s)); } catch (e) { /* rien */ }
    }
    // a la fin d'une animation : fin() une fois, puis l'animation est annulee (son fill ne reste pas sur l'element)
    function finir(a, fin) {
        let fait = false;
        a.onfinish = () => { if (fait) return; fait = true; appeler(fin); try { a.cancel(); } catch (e) { /* rien */ } };
        return a;
    }
    const inerte = (c) => {
        c.removeAttribute('id');
        c.querySelectorAll('[id]').forEach((x) => x.removeAttribute('id'));
        c.setAttribute('aria-hidden', 'true');
        c.inert = true;
        return c;
    };
    const listerEls = (items) => (typeof items === 'function' ? Array.from(items() || [])
        : items instanceof Element ? Array.from(items.children) : Array.from(items || []));
    function centreDe(x) {
        if (x && typeof x.clientX === 'number') return { x: x.clientX, y: x.clientY };
        if (x && typeof x.getBoundingClientRect === 'function') { const r = x.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; }
        if (x && typeof x.x === 'number' && typeof x.y === 'number') return { x: x.x, y: x.y };
        return { x: (G.innerWidth || 0) / 2, y: (G.innerHeight || 0) / 2 };
    }
    function svgEl(vb, cls, attrs) {
        const s = D.createElementNS(NS, 'svg');
        s.setAttribute('viewBox', vb);
        if (cls) s.setAttribute('class', cls);
        s.setAttribute('aria-hidden', 'true');
        s.setAttribute('focusable', 'false');
        for (const [k, v] of Object.entries(attrs || {})) s.setAttribute(k, v);
        return s;
    }
    function chemin(s, d, cls) {
        const p = D.createElementNS(NS, 'path');
        p.setAttribute('d', d);
        if (cls) p.setAttribute('class', cls);
        s.appendChild(p);
        return p;
    }
    // un calque fixe au centre d'un element (l'anneau qui part, les eclats) : rien n'est ajoute DANS l'element de l'appli
    function calque(el, cls) {
        const r = el.getBoundingClientRect();
        const b = D.createElement('span');
        b.className = cls;
        b.setAttribute('aria-hidden', 'true');
        b.style.left = (r.left + r.width / 2).toFixed(1) + 'px';
        b.style.top = (r.top + r.height / 2).toFixed(1) + 'px';
        b.style.setProperty('--kb-size', Math.max(r.width, r.height).toFixed(1) + 'px');
        D.body.appendChild(b);
        return { b, taille: Math.max(r.width, r.height) };
    }
    // l'onde qui part d'un bouton (Lecture, la goutte) : un anneau qui grandit et s'efface
    function onde(el, o) {
        if (!peut(el) || !D.body) return false;
        const { b } = calque(el, 'kburst is-wave');
        if (o && o.color) b.style.setProperty('--kb-color', String(o.color));
        else b.style.color = G.getComputedStyle(el).color;
        const i = D.createElement('i'); i.className = 'kburst__ring'; b.appendChild(i);
        finir(i.animate([{ scale: '1', opacity: 0.5 }, { scale: '1.6', opacity: 0 }], { duration: 520, easing: 'ease-out' }), () => b.remove());
        return true;
    }

    /* ── bump, counter : la cible qui sursaute, le chiffre qui change d'un cran (s2·m1, s9·a3, s9·b3, s4·d3, s10·m1) ──
       counter pose le nouveau texte tout de suite. En montant : il saute d'un cran (420 ms) ; en descendant, la pastille
       se degonfle (320 ms) ; hideZero : a zero elle rentre (220 ms) puis el.hidden, et ressort au premier chiffre. */
    function bump(el, o) {
        if (!peut(el)) return false;
        const k = (o && +o.scale) || 1.2;
        el.animate([{ scale: '1' }, { scale: String(k), offset: 0.35 }, { scale: '0.96', offset: 0.7 }, { scale: '1' }], { duration: 420, easing: 'ease-out' });
        return true;
    }
    const rentrees = new WeakMap();
    function counter(el, valeur, o) {
        if (!el) return false;
        o = o || {};
        const txt = valeur == null ? '' : String(valeur);
        const avant = parseFloat(el.textContent), n = parseFloat(txt);
        const r = rentrees.get(el);
        if (r) { rentrees.delete(el); r.cancel(); }
        if (el.textContent !== txt) el.textContent = txt;
        if (o.hideZero && (!txt || n === 0)) {
            if (el.hidden) return false;
            if (!peut(el)) { el.hidden = true; return false; }
            const a = el.animate([{ scale: '1', opacity: 1 }, { scale: '0', opacity: 0 }], { duration: 220, easing: 'ease-in', fill: 'forwards' });
            rentrees.set(el, a);
            finir(a, () => { rentrees.delete(el); el.hidden = true; });
            return true;
        }
        const sortait = el.hidden;
        if (sortait) el.hidden = false;
        if (!peut(el)) return false;
        if (sortait) { el.animate([{ scale: '0' }, { scale: '1.2', offset: 0.6 }, { scale: '1' }], { duration: 360, easing: 'ease-out' }); return true; }
        const monte = o.dir ? o.dir > 0 : !(n < avant);
        if (monte) el.animate([{ translate: '0 0', scale: '1' }, { translate: '0 -0.3em', scale: '1.25', offset: 0.4 }, { translate: '0 0', scale: '1' }], { duration: 420, easing: RESSORT });
        else el.animate([{ scale: '1' }, { scale: '0.8', offset: 0.4 }, { scale: '1' }], { duration: 320, easing: 'ease-out' });
        return true;
    }

    /* ── flyTo : une copie qui vole en arc jusqu'a la cible (s2·m1 Add to Queue, s5·a3 le coeur vers Liked Tracks, s9·g6 le
       lien vers le presse-papiers, s14·m3, s11·b7) ──────────────────────────────────────────────────────────────────────
       Deux lectures au debut (la source, la cible), puis une seule animation de transform sur une copie fixe (13 points
       d'une parabole, 600 ms) ; a l'arrivee la copie s'en va, la cible sursaute (bump), onArrive() part, et le son (drop).
       o.el : ce qui vole (sinon une copie de la source) ; o.scale : la taille d'arrivee ; o.arc : la hauteur de l'arc. */
    function flyTo(src, dst, o) {
        o = o || {};
        if (!src || !dst || !D.body || !peut(src) || !peut(dst)) { sonner(o, 'drop'); appeler(o.onArrive); return false; }
        const a = src.getBoundingClientRect(), b = dst.getBoundingClientRect();
        const cs = G.getComputedStyle(src);
        const f = inerte(o.el instanceof Element ? o.el : src.cloneNode(true));
        f.classList.add('kfly');
        const st = f.style;
        st.left = a.left.toFixed(1) + 'px'; st.top = a.top.toFixed(1) + 'px';
        st.width = a.width.toFixed(1) + 'px'; st.height = a.height.toFixed(1) + 'px';
        st.color = cs.color;
        if (!(o.el instanceof Element)) {
            st.borderRadius = cs.borderRadius; st.backgroundColor = cs.backgroundColor;
            st.backgroundImage = cs.backgroundImage; st.backgroundSize = cs.backgroundSize; st.backgroundPosition = cs.backgroundPosition;
        }
        D.body.appendChild(f);
        const dx = b.left + b.width / 2 - (a.left + a.width / 2), dy = b.top + b.height / 2 - (a.top + a.height / 2);
        const fin = o.scale != null ? +o.scale : Math.max(0.25, Math.min(1, Math.min(b.width / Math.max(1, a.width), b.height / Math.max(1, a.height))));
        const h = o.arc != null ? +o.arc : Math.min(120, 30 + Math.hypot(dx, dy) * 0.25);
        const rot = +o.rotate || 0;
        const k = [];
        for (let i = 0; i <= 12; i++) {
            const t = i / 12;
            k.push({ transform: `translate(${(dx * t).toFixed(1)}px, ${(dy * t - h * 4 * t * (1 - t)).toFixed(1)}px) scale(${(1 - (1 - fin) * t).toFixed(3)}) rotate(${(rot * t).toFixed(1)}deg)`, opacity: t > 0.92 ? 0 : 1 });
        }
        finir(f.animate(k, { duration: o.duration || 600, easing: ARC }), () => {
            f.remove();
            if (o.bump !== false) bump(dst, { scale: o.bumpScale || 1.15 });
            sonner(o, 'drop');
            appeler(o.onArrive);
        });
        return true;
    }

    /* ── like : le coeur (s5·a3, s8·d1, s9·a3, s14·m4) ─────────────────────────────────────────────────────────
       Pose aria-pressed et .is-liked tout de suite. En aimant : le coeur se tasse puis rebondit (460 ms), un anneau et six
       eclats partent de lui (520 ms, un calque fixe, rien dans le bouton) ; o.target : un petit coeur plein file vers la
       cible (« Titres aimes »), qui sursaute ; o.counter : { el, value } fait monter le compteur. En retirant : un petit
       tassement. Couleur : --kaona-like. Le dessin : like.icon() (contour, plein quand le bouton est aime). → true si anime. */
    const COEUR = 'M12 20.3s-7.6-4.6-9.2-9.3C1.7 7.6 3.9 4.4 7.2 4.2c2-.1 3.6 1 4.8 2.7 1.2-1.7 2.8-2.8 4.8-2.7 3.3.2 5.5 3.4 4.4 6.8-1.6 4.7-9.2 9.3-9.2 9.3z';
    function likeIcon(o) {
        const s = svgEl('0 0 24 24', 'klike__ic' + (o && o.full ? ' is-full' : '') + (o && o.className ? ' ' + o.className : ''),
            { width: '1em', height: '1em', fill: 'none', stroke: 'currentColor', 'stroke-width': '1.9', 'stroke-linejoin': 'round' });
        chemin(s, COEUR);
        return s;
    }
    function eclats(el) {
        if (!D.body) return;
        const { b, taille } = calque(el, 'kburst');
        const anneau = D.createElement('i'); anneau.className = 'kburst__ring'; b.appendChild(anneau);
        anneau.animate([{ scale: '0.4', opacity: 0.6 }, { scale: '1.5', opacity: 0 }], { duration: 480, easing: 'ease-out' });
        let der = null;
        for (let k = 0; k < 6; k++) {
            const p = D.createElement('i'); p.className = 'kburst__dot'; b.appendChild(p);
            const ang = k * 60 - 90, dist = (taille * 0.85).toFixed(1);
            der = p.animate([{ transform: `rotate(${ang}deg) translateY(0) scale(1)`, opacity: 1 }, { transform: `rotate(${ang}deg) translateY(-${dist}px) scale(0.3)`, opacity: 0 }],
                { duration: 460, delay: 60, easing: 'cubic-bezier(0.2, 0.7, 0.3, 1)' });
        }
        finir(der, () => b.remove());
    }
    function like(btn, on, o) {
        if (!btn) return false;
        o = o || {};
        on = !!on;
        btn.classList.add('klike');
        btn.classList.toggle('is-liked', on);
        btn.setAttribute('aria-pressed', on ? 'true' : 'false');
        if (o.counter) counter(o.counter.el, o.counter.value, o.counter);
        const ic = (o.icon instanceof Element && o.icon) || btn.querySelector('svg') || btn;
        if (!on) {
            if (peut(ic)) ic.animate([{ scale: '1' }, { scale: '0.86' }, { scale: '1' }], { duration: 200, easing: 'ease-out' });
            return false;
        }
        if (!peut(btn)) { sonner(o, 'drop'); appeler(o.onArrive); return false; }
        ic.animate([{ scale: '1' }, { scale: '0.72', offset: 0.25 }, { scale: '1.22', offset: 0.6 }, { scale: '1' }], { duration: 460, easing: 'ease-out' });
        if (o.burst !== false) eclats(btn);
        if (o.target) {
            const h = likeIcon({ full: true });
            h.style.color = G.getComputedStyle(ic).color;
            flyTo(ic, o.target, { el: h, scale: 0.7, arc: 46, duration: 560, sound: o.sound, onArrive: o.onArrive });
        } else { sonner(o, 'drop'); appeler(o.onArrive); }
        return true;
    }

    /* ── playPause : Lecture qui devient Pause (s2·m2) ─────────────────────────────────────────────────────────
       playPause.icon(enLecture) : un SVG de 1em en deux moities (le triangle coupe en deux ; en lecture, deux barres).
       playPause(bouton | svg, enLecture) pose le dessin final tout de suite ; puis chaque moitie glisse vers sa forme
       (la propriete d, 260 ms, sur ce petit SVG seulement), le bouton s'enfonce d'un rien et lache une onde (520 ms).
       Sans la propriete d (Safari, WKWebView) : l'icone tourne d'un quart en s'eclaircissant (transform). Aucun son :
       la musique repond (regle de Kaona Player). → true si l'etat a change. */
    const PP = {
        play: ['M7 5L12.75 8.65L12.75 15.35L7 19Z', 'M12.75 8.65L18.5 12L18.5 12L12.75 15.35Z'],
        pause: ['M6.4 5L10.2 5L10.2 19L6.4 19Z', 'M13.8 5L17.6 5L17.6 19L13.8 19Z'],
    };
    const dCss = typeof CSS !== 'undefined' && typeof CSS.supports === 'function' && CSS.supports('d', 'path("M0 0")');
    function ppIcon(enLecture, o) {
        const etat = enLecture ? 'pause' : 'play';
        const s = svgEl('0 0 24 24', 'kpp' + (o && o.className ? ' ' + o.className : ''), { width: '1em', height: '1em', fill: 'currentColor', 'data-state': etat });
        chemin(s, PP[etat][0]); chemin(s, PP[etat][1]);
        return s;
    }
    function playPause(cible, enLecture, o) {
        o = o || {};
        if (!cible) return false;
        const svg = cible.matches && cible.matches('svg.kpp') ? cible : (cible.querySelector ? cible.querySelector('svg.kpp') : null);
        if (!svg) return false;
        const etat = enLecture ? 'pause' : 'play';
        const avant = svg.getAttribute('data-state') === 'pause' ? 'pause' : 'play';
        if (avant === etat) return false;
        svg.setAttribute('data-state', etat);
        const ps = Array.from(svg.querySelectorAll('path')).slice(0, 2);
        ps.forEach((p, i) => { p.getAnimations().forEach((a) => a.cancel()); p.setAttribute('d', PP[etat][i]); });
        const btn = svg.closest('button, [role="button"]') || svg;
        if (!peut(svg)) return true;
        if (dCss) ps.forEach((p, i) => p.animate([{ d: `path("${PP[avant][i]}")` }, { d: `path("${PP[etat][i]}")` }], { duration: 260, easing: 'cubic-bezier(0.33, 1, 0.68, 1)' }));
        else svg.animate([{ opacity: 0.25, scale: '0.7', rotate: enLecture ? '-90deg' : '90deg' }, { opacity: 1, scale: '1', rotate: '0deg' }], { duration: 260, easing: DOUX });
        if (btn !== svg && o.press !== false) btn.animate([{ scale: '1' }, { scale: '0.92', offset: 0.35 }, { scale: '1' }], { duration: 260, easing: 'ease-out' });
        if (o.wave !== false) onde(btn, o);
        return true;
    }

    /* ── volume : le reglage du volume (s3·a1 le haut-parleur, s5·a5 la bulle, s15·g10 couper qui se vide) ───────
       Un bouton haut-parleur (ses deux ondes s'eteignent une a une en baissant ; coupe, un trait le barre) et une glissiere
       (role slider : souris, doigt, fleches +-5 %, Page +-10 %, Debut / Fin). Le plein et le bouton suivent par transform
       (--kv), la bulle donne le chiffre pendant le reglage. Couper ne fait pas sauter a zero : le plein se vide en glissant
       (440 ms, une transition CSS), « remettre le son » le remplit jusqu'au niveau d'avant. Aucun son (la musique repond).
       → { el, value(), set(v), muted(), mute(b), destroy() } ; onInput(v) pendant, onChange(v) a la fin, onMute(coupe). */
    function hautParleur(cls) {
        const s = svgEl('0 0 24 24', cls, { fill: 'none', stroke: 'currentColor', 'stroke-width': '1.8', 'stroke-linecap': 'round', 'stroke-linejoin': 'round' });
        chemin(s, 'M4 9.5h3l4.5-3.8v12.6L7 14.5H4z', 'kvol__body');
        chemin(s, 'M15 9.2a4 4 0 0 1 0 5.6', 'kvol__w1');
        chemin(s, 'M17.8 6.6a7.6 7.6 0 0 1 0 10.8', 'kvol__w2');
        chemin(s, 'M4.5 4.5l15 15', 'kvol__x');
        return s;
    }
    function volumeCreate(opts) {
        const o = opts || {};
        let v = borne01(o.value == null ? 0.8 : o.value), muet = !!o.muted, avant = v > 0 ? v : 0.5, glisse = false, bulleT = 0, finT = 0, rect = null;
        const el = D.createElement('div');
        el.className = 'kvol' + (o.className ? ' ' + o.className : '');
        const bm = D.createElement('button');
        bm.type = 'button'; bm.className = 'kvol__mute';
        bm.appendChild(hautParleur('kvol__spk'));
        const tr = D.createElement('div');
        tr.className = 'kvol__track';
        tr.tabIndex = 0;
        tr.setAttribute('role', 'slider');
        tr.setAttribute('aria-valuemin', '0');
        tr.setAttribute('aria-valuemax', '100');
        if (o.label) tr.setAttribute('aria-label', String(o.label));
        const fill = D.createElement('i'); fill.className = 'kvol__fill';
        const run = D.createElement('span'); run.className = 'kvol__run';
        const knob = D.createElement('i'); knob.className = 'kvol__knob';
        const bub = D.createElement('span'); bub.className = 'kvol__bub'; bub.setAttribute('aria-hidden', 'true');
        run.append(knob, bub);
        tr.append(fill, run);
        el.append(bm, tr);
        const pct = (x) => Math.round(x * 100);
        function peindre() {
            const x = muet ? 0 : v;
            el.style.setProperty('--kv', x.toFixed(4));
            el.classList.toggle('is-muted', muet || x === 0);
            el.classList.toggle('is-low', x > 0 && x <= 0.55);
            tr.setAttribute('aria-valuenow', String(pct(x)));
            tr.setAttribute('aria-valuetext', typeof o.valueText === 'function' ? String(o.valueText(pct(x), muet)) : String(pct(x)));
            bm.setAttribute('aria-pressed', muet ? 'true' : 'false');
            bm.setAttribute('aria-label', String(muet ? (o.unmuteLabel || 'Unmute') : (o.muteLabel || 'Mute')));
            if (bub.textContent !== String(pct(x))) bub.textContent = String(pct(x));
        }
        function glisser() {
            if (calm()) return;
            el.classList.add('is-gliding');
            clearTimeout(finT);
            finT = setTimeout(() => el.classList.remove('is-gliding'), 480);
        }
        function bulle() {
            el.classList.add('is-bub');
            clearTimeout(bulleT);
            bulleT = setTimeout(() => el.classList.remove('is-bub'), 900);
        }
        function poser(x, dire) {
            const n = borne01(x), change = n !== v || muet;
            v = n;
            if (v > 0) { avant = v; if (muet) { muet = false; appeler(o.onMute, false); } }
            peindre();
            if (dire && change) appeler(o.onInput, v);
            return change;
        }
        function couper(b, dire) {
            b = !!b;
            if (b === muet && !(b === false && v === 0)) return;
            glisser();
            if (b) { if (v > 0) avant = v; muet = true; }
            else { muet = false; if (v === 0) v = avant || 0.5; }
            peindre();
            if (dire) appeler(o.onMute, muet);
        }
        bm.addEventListener('click', () => couper(!(muet || v === 0), true));
        const depuis = (e) => {
            const r = rect;
            let x = (e.clientX - r.left - 6) / Math.max(1, r.width - 12);
            if (rtl()) x = 1 - x;
            poser(x, true);
        };
        tr.addEventListener('pointerdown', (e) => {
            if (e.button != null && e.button !== 0) return;
            e.preventDefault();
            rect = tr.getBoundingClientRect();
            glisse = true;
            el.classList.add('is-drag');
            if (!calm()) el.classList.add('is-jump');
            try { tr.setPointerCapture(e.pointerId); } catch (er) { /* rien */ }
            try { tr.focus({ preventScroll: true, focusVisible: false }); } catch (er) { /* rien */ }
            depuis(e);
        });
        tr.addEventListener('pointermove', (e) => { if (!glisse) return; el.classList.remove('is-jump'); depuis(e); });
        const haut = () => { if (!glisse) return; glisse = false; el.classList.remove('is-drag', 'is-jump'); bulle(); appeler(o.onChange, v); };
        tr.addEventListener('pointerup', haut);
        tr.addEventListener('pointercancel', haut);
        tr.addEventListener('lostpointercapture', haut);
        tr.addEventListener('keydown', (e) => {
            const m = { ArrowUp: 0.05, ArrowRight: 0.05, ArrowDown: -0.05, ArrowLeft: -0.05, PageUp: 0.1, PageDown: -0.1 };
            let x = null;
            const base = muet ? 0 : v;
            if (e.key in m) x = base + (rtl() && (e.key === 'ArrowLeft' || e.key === 'ArrowRight') ? -m[e.key] : m[e.key]);
            else if (e.key === 'Home') x = 0;
            else if (e.key === 'End') x = 1;
            if (x == null) return;
            e.preventDefault(); e.stopPropagation();
            bulle();
            if (poser(Math.round(x * 100) / 100, true)) appeler(o.onChange, v);
        });
        peindre();
        return {
            el,
            value: () => v,
            set(x) { if (!glisse) poser(x, false); },
            muted: () => muet || v === 0,
            mute(b) { couper(b, false); },
            destroy() { clearTimeout(bulleT); clearTimeout(finT); el.remove(); },
        };
    }

    /* ── hud : le carre du volume facon Mac (s6·b2) ─────────────────────────────────────────────────────────────
       Un carre de verre en bas au centre, une icone et seize paves ; il apparait (transition), suit la valeur, et s'efface
       1,3 s apres le dernier appel. Pour le volume au clavier, la luminosite, l'exposition de Kaona Frame. label : ce que
       dit le lecteur d'ecran (le texte de l'appli). → { el, hide() } */
    let hudEl = null, hudIc = null, hudSeg = null, hudDire = null, hudT = 0;
    function hudHide() { clearTimeout(hudT); if (hudEl) hudEl.classList.remove('is-on'); }
    function hudShow(o) {
        o = o || {};
        if (!D.body) return { el: null, hide() {} };
        if (!hudEl || !hudEl.isConnected) {
            hudEl = D.createElement('div');
            hudEl.className = 'khud';
            hudEl.setAttribute('aria-hidden', 'true');
            hudIc = D.createElement('span'); hudIc.className = 'khud__ic';
            hudSeg = D.createElement('span'); hudSeg.className = 'khud__seg';
            for (let k = 0; k < 16; k++) hudSeg.appendChild(D.createElement('i'));
            hudEl.append(hudIc, hudSeg);
            hudDire = D.createElement('p');
            hudDire.className = 'ktoast-live';
            hudDire.setAttribute('aria-live', 'polite');
            D.body.append(hudEl, hudDire);
        }
        hudEl.className = 'khud' + (o.className ? ' ' + o.className : '') + (hudEl.classList.contains('is-on') ? ' is-on' : '');
        const ic = o.icon instanceof Element ? o.icon : hautParleur('kvol__spk');
        hudIc.replaceChildren(ic);
        const n = Math.round(borne01(o.value) * 16);
        hudEl.classList.toggle('is-muted', n === 0 && !(o.icon instanceof Element));
        hudEl.classList.toggle('is-low', n > 0 && n <= 9 && !(o.icon instanceof Element));
        Array.from(hudSeg.children).forEach((x, k) => x.classList.toggle('is-on', k < n));
        if (o.label && hudDire.textContent !== String(o.label)) hudDire.textContent = String(o.label);
        hudEl.getBoundingClientRect();
        hudEl.classList.add('is-on');
        clearTimeout(hudT);
        hudT = setTimeout(hudHide, Math.max(400, +o.timeout || 1300));
        return { el: hudEl, hide: hudHide };
    }

    /* ── pill : la pastille qui glisse d'un onglet a l'autre (s3·a3, s9·b5, s13·d8) ─────────────────────────────
       pill(conteneur, actif) cree au besoin une pastille (.kpill, sous les onglets) et la pose sur l'onglet actif ; si elle
       etait ailleurs, elle y glisse (translate + scale depuis l'ancienne place, 340 ms, et depasse d'un rien). Une lecture
       du conteneur et de l'onglet, rien d'autre. A rappeler quand la taille change (o.instant : sans glisser). → la pastille */
    const pastilles = new WeakMap();
    function pill(hote, actif, o) {
        if (!hote) return null;
        o = o || {};
        let p = null;
        for (const c of hote.children) if (c.classList.contains('kpill')) { p = c; break; }
        if (!p) {
            p = D.createElement('span');
            p.className = 'kpill' + (o.className ? ' ' + o.className : '');
            p.setAttribute('aria-hidden', 'true');
            hote.prepend(p);
            hote.classList.add('kpill-host');
        }
        if (!actif || !actif.isConnected || !actif.getClientRects().length) { p.classList.add('is-off'); pastilles.delete(hote); return p; }
        const hr = hote.getBoundingClientRect(), ar = actif.getBoundingClientRect();
        const ox = hr.left + hote.clientLeft - hote.scrollLeft, oy = hr.top + hote.clientTop - hote.scrollTop;
        let a = pastilles.get(hote);
        if (a && p.getAnimations().length) { const pr = p.getBoundingClientRect(); a = { x: pr.left - ox, y: pr.top - oy, w: pr.width, h: pr.height }; }
        const n = { x: ar.left - ox, y: ar.top - oy, w: ar.width, h: ar.height };
        pastilles.set(hote, n);
        const st = p.style;
        st.left = n.x.toFixed(2) + 'px'; st.top = n.y.toFixed(2) + 'px';
        st.width = n.w.toFixed(2) + 'px'; st.height = n.h.toFixed(2) + 'px';
        p.classList.remove('is-off');
        p.getAnimations().forEach((x) => x.cancel());
        if (!a || o.instant || calm() || D.hidden) return p;
        const dx = a.x - n.x, dy = a.y - n.y, sx = a.w / Math.max(1, n.w), sy = a.h / Math.max(1, n.h);
        if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5 && Math.abs(sx - 1) < 0.01 && Math.abs(sy - 1) < 0.01) return p;
        p.animate([{ transform: `translate(${dx.toFixed(1)}px, ${dy.toFixed(1)}px) scale(${sx.toFixed(4)}, ${sy.toFixed(4)})` }, { transform: 'none' }],
            { duration: o.duration || 340, easing: GLISSE });
        return p;
    }

    /* ── toggle : l'interrupteur qui s'etire comme une goutte (s2·d2) ─────────────────────────────────────────────
       Un bouton role="switch" ; aria-checked est pose tout de suite. Appuye, le bouton rond s'allonge (scale) ; relache,
       il file de l'autre cote avec un petit rebond (transitions CSS, 280 ms). Au clavier, la meme goutte en une fois.
       Couleurs : --ktg-on (l'accent), --ktg-off, --ktg-knob ; taille : --ktg-w, --ktg-h. o.sound : toggle-on / toggle-off.
       → { el, checked(), set(b), toggle(), destroy() } ; toggle.enhance(checkbox) habille une case existante. */
    function toggleCreate(opts) {
        const o = opts || {};
        let on = !!o.checked, parDoigt = false;
        const b = D.createElement('button');
        b.type = 'button';
        b.className = 'ktoggle' + (o.className ? ' ' + o.className : '');
        b.setAttribute('role', 'switch');
        if (o.label) b.setAttribute('aria-label', String(o.label));
        if (o.labelledBy) b.setAttribute('aria-labelledby', String(o.labelledBy));
        if (o.disabled) b.disabled = true;
        const k = D.createElement('span');
        k.className = 'ktoggle__knob';
        k.setAttribute('aria-hidden', 'true');
        b.appendChild(k);
        function poser(x, dire) {
            x = !!x;
            const change = x !== on;
            on = x;
            b.setAttribute('aria-checked', on ? 'true' : 'false');
            if (dire && change) { sonner(o, on ? 'toggle-on' : 'toggle-off'); appeler(o.onChange, on); }
            return change;
        }
        const lacher = () => b.classList.remove('is-press');
        b.addEventListener('pointerdown', (e) => { if (e.button != null && e.button !== 0) return; parDoigt = true; if (!calm()) b.classList.add('is-press'); });
        b.addEventListener('pointerup', lacher);
        b.addEventListener('pointerleave', () => { lacher(); parDoigt = false; });
        b.addEventListener('pointercancel', () => { lacher(); parDoigt = false; });
        b.addEventListener('click', () => {
            const doigt = parDoigt;
            parDoigt = false;
            lacher();
            poser(!on, true);
            if (!doigt && peut(k)) k.animate([{ scale: '1 1' }, { scale: '1.38 1', offset: 0.3 }, { scale: '1 1' }], { duration: 320, easing: 'ease-out' });
        });
        poser(on, false);
        return {
            el: b,
            checked: () => on,
            set(x) { poser(x, false); },
            toggle() { poser(!on, true); return on; },
            destroy() { b.remove(); },
        };
    }
    function toggleEnhance(input, opts) {
        if (!input || input.type !== 'checkbox') return null;
        if (input._ktoggle) return input._ktoggle;
        const o = Object.assign({}, opts || {});
        const etiquette = o.label || input.getAttribute('aria-label') || (input.labels && input.labels[0] ? input.labels[0].textContent.trim() : '');
        const inst = toggleCreate({
            checked: input.checked, label: etiquette, disabled: input.disabled, className: o.className, sound: o.sound,
            onChange(v) {
                if (input.checked !== v) { input.checked = v; input.dispatchEvent(new Event('change', { bubbles: true })); }
                appeler(o.onChange, v);
            },
        });
        input.classList.add('kselect-native-sr');
        input.setAttribute('aria-hidden', 'true');
        input.tabIndex = -1;
        input.insertAdjacentElement('afterend', inst.el);
        const surNatif = () => inst.set(input.checked);
        input.addEventListener('change', surNatif);
        const api = Object.assign({}, inst, {
            destroy() {
                input.removeEventListener('change', surNatif);
                input.classList.remove('kselect-native-sr');
                input.removeAttribute('aria-hidden');
                input.removeAttribute('tabindex');
                delete input._ktoggle;
                inst.destroy();
            },
        });
        input._ktoggle = api;
        return api;
    }

    /* ── themeRipple : clair / sombre en cercle, la couleur d'accent qui se repand (s3·b1, s6·b6, s8·b6, s13·m1) ─────
       mode 'cover' (le theme) : un disque de la couleur du NOUVEAU fond (o.color) s'ouvre depuis le bouton (scale, 420 ms),
       appliquer() part quand il couvre tout, puis le disque s'efface (240 ms) sur le nouveau theme. mode 'wave' (l'accent) :
       appliquer() tout de suite, et une onde de la nouvelle couleur part du bouton (700 ms). Une grande surface : sautee
       aussi en kaona-lite et data-perf="low" (appliquer() tout de suite). → true si anime. */
    function themeRipple(origine, appliquer, o) {
        o = o || {};
        const mode = o.mode === 'wave' ? 'wave' : 'cover';
        if (calm() || D.hidden || !D.body) { appeler(appliquer); return false; }
        const c = centreDe(origine);
        const W = G.innerWidth || html.clientWidth, H = G.innerHeight || html.clientHeight;
        const R = Math.ceil(Math.hypot(Math.max(c.x, W - c.x), Math.max(c.y, H - c.y))) + 2;
        const d = D.createElement('div');
        d.className = 'kripple is-' + mode;
        d.setAttribute('aria-hidden', 'true');
        const st = d.style;
        st.left = (c.x - R).toFixed(1) + 'px'; st.top = (c.y - R).toFixed(1) + 'px';
        st.width = st.height = (2 * R) + 'px';
        if (o.color) st.setProperty('--kr-color', String(o.color));
        D.body.appendChild(d);
        if (mode === 'wave') {
            appeler(appliquer);
            finir(d.animate([{ scale: '0', opacity: 0.55 }, { scale: '1', opacity: 0 }], { duration: o.duration || 700, easing: 'cubic-bezier(0.2, 0.7, 0.3, 1)' }), () => d.remove());
            return true;
        }
        finir(d.animate([{ scale: '0' }, { scale: '1' }], { duration: o.duration || 420, easing: 'cubic-bezier(0.6, 0, 0.2, 1)' }), () => {
            appeler(appliquer);
            finir(d.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 240, easing: 'ease-out', fill: 'forwards' }), () => d.remove());
        });
        return true;
    }

    /* ── confirm : Save / Export / Send qui confirment (s2·h3, s4·d2, s6·c4, s10·e6) ────────────────────────────
       confirm(bouton, o) met le bouton au travail : aria-busy, un reflet qui passe en boucle TANT QUE le travail dure
       (la seule animation qui dure, et seulement pendant ce temps), o.label (« Exporting… ») ; progress(p) remplit le
       bouton (scaleX). done(texte) : le reflet s'arrete, le bouton passe au vert (--kaona-yes), une coche se dessine avec
       le texte, puis apres o.hold (1,6 s) le bouton revient tel quel. fail(texte) : il secoue la tete et revient.
       o.work : une promesse (ou une fonction qui en rend une) → done / fail tout seuls. Pendant le travail,
       bouton.dataset.kaonaBusy vaut '1' : l'appli ignore les clics. o.sound : done / error.
       → { progress(p), done(texte), fail(texte), reset(), busy() } */
    function confirm(btn, opts) {
        if (!btn) return null;
        const o = opts || {};
        if (btn._kconfirm) btn._kconfirm.reset();
        let lbl = null, fill = null, reflet = null;
        for (const c of btn.children) {
            if (c.classList.contains('kconfirm__lbl')) lbl = c;
            else if (c.classList.contains('kconfirm__fill')) fill = c;
            else if (c.classList.contains('kconfirm__shine')) reflet = c;
        }
        if (!lbl) { lbl = D.createElement('span'); lbl.className = 'kconfirm__lbl'; lbl.append(...Array.from(btn.childNodes)); btn.appendChild(lbl); }
        if (!fill) { fill = D.createElement('i'); fill.className = 'kconfirm__fill'; fill.setAttribute('aria-hidden', 'true'); btn.prepend(fill); }
        if (!reflet) { reflet = D.createElement('i'); reflet.className = 'kconfirm__shine'; reflet.setAttribute('aria-hidden', 'true'); fill.after(reflet); }
        const orig = Array.from(lbl.childNodes);
        const relabel = (noeuds) => {
            lbl.replaceChildren(...noeuds);
            if (peut(lbl)) lbl.animate([{ opacity: 0, scale: '0.9' }, { opacity: 1, scale: '1' }], { duration: 200, easing: DOUX });
        };
        btn.classList.add('kconfirm', 'is-busy');
        btn.classList.remove('is-done', 'is-fail', 'has-progress');
        btn.setAttribute('aria-busy', 'true');
        btn.dataset.kaonaBusy = '1';
        if (o.label != null) relabel([D.createTextNode(String(o.label))]);
        let tourne = peut(btn) ? reflet.animate([{ transform: 'translateX(-100%)' }, { transform: 'translateX(260%)' }], { duration: 1100, iterations: Infinity, easing: 'ease-in-out' }) : null;
        let fini = false, tenir = 0;
        const arreter = () => { if (tourne) { tourne.cancel(); tourne = null; } };
        function restaurer() {
            clearTimeout(tenir);
            arreter();
            fill.style.transform = '';
            btn.classList.remove('is-busy', 'is-done', 'is-fail', 'has-progress');
            btn.removeAttribute('aria-busy');
            delete btn.dataset.kaonaBusy;
            if (btn._kconfirm === api) btn._kconfirm = null;
            relabel(orig);
        }
        const api = {
            busy: () => !fini,
            progress(p) { if (fini) return; btn.classList.add('has-progress'); fill.style.transform = `scaleX(${borne01(p).toFixed(4)})`; },
            done(texte) {
                if (fini) return;
                fini = true;
                arreter();
                btn.classList.remove('is-busy');
                btn.classList.add('is-done');
                btn.removeAttribute('aria-busy');
                const t = texte != null ? texte : o.doneLabel;
                relabel(t != null && t !== '' ? [check(), D.createTextNode(String(t))] : [check()]);
                sonner(o, 'done');
                appeler(o.onDone);
                tenir = setTimeout(restaurer, o.hold != null ? Math.max(0, +o.hold) : 1600);
            },
            fail(texte) {
                if (fini) return;
                fini = true;
                arreter();
                btn.classList.remove('is-busy');
                btn.classList.add('is-fail');
                btn.removeAttribute('aria-busy');
                const t = texte != null ? texte : o.failLabel;
                if (t != null && t !== '') relabel([D.createTextNode(String(t))]);
                shake(btn);
                sonner(o, 'error');
                appeler(o.onFail);
                tenir = setTimeout(restaurer, t ? (o.hold != null ? Math.max(0, +o.hold) : 1600) : 440);
            },
            reset() { fini = true; restaurer(); },
        };
        btn._kconfirm = api;
        if (o.work != null) {
            let w;
            try { w = typeof o.work === 'function' ? o.work(api) : o.work; } catch (e) { w = Promise.reject(e); }
            Promise.resolve(w).then((r) => api.done(typeof o.doneLabel === 'function' ? o.doneLabel(r) : undefined), () => api.fail());
        }
        return api;
    }

    /* ── cascade : les elements qui arrivent l'un apres l'autre (s3·a2 les resultats, s2·d1 les lignes d'un menu,
       s7·b5 la file, s4·b3, s8·b4, s10·e4) ────────────────────────────────────────────────────────────────────
       Chaque element monte de 8 px en apparaissant (260 ms), 35 ms apres le precedent, douze au plus (les suivants sont la
       tout de suite). o.key(el) : seuls les NOUVEAUX arrivent (pour une recherche qu'on tape : ceux deja vus ne bougent
       pas) ; o.distance, o.stagger, o.max, o.scale. → combien ont ete animes. */
    const vus = new WeakMap();
    function cascade(items, o) {
        o = o || {};
        const boite = items instanceof Element ? items : (o.container instanceof Element ? o.container : null);
        const els = listerEls(items);
        const cle = typeof o.key === 'function' ? (el) => String(o.key(el)) : null;
        const deja = cle && boite ? vus.get(boite) : null;
        if (cle && boite) vus.set(boite, new Set(els.map(cle)));
        if (calm() || D.hidden) return 0;
        const pas = o.stagger != null ? +o.stagger : 35, max = o.max != null ? +o.max : 12, dist = o.distance != null ? +o.distance : 8;
        let k = 0;
        for (const el of els) {
            if (k >= max) break;
            if (deja && deja.has(cle(el))) continue;
            if (!el.getClientRects().length) continue;
            const de = { opacity: 0, translate: `0 ${dist}px` }, a = { opacity: 1, translate: '0 0' };
            if (o.scale) { de.scale = String(o.scale); a.scale = '1'; }
            el.animate([de, a], { duration: o.duration || 260, delay: k * pas, easing: 'ease-out', fill: 'backwards' });
            k++;
        }
        return k;
    }

    /* ── highlight : le surligneur qui passe sur les mots trouves (s15·s1, s8·f2) ────────────────────────────────
       highlight(racine, requete) retire les marques d'avant, puis entoure chaque occurrence (sans tenir compte des
       majuscules ni des accents) d'un <mark class="kmark"> ; un trait de surligneur passe sur chacune, de gauche a droite et
       l'une apres l'autre (scaleX, 500 ms, 90 ms d'ecart, 24 au plus). Seuls les noeuds texte sont touches (jamais du
       HTML) ; rien dans script, style, textarea, input, ni [data-kaona-nohl]. Couleur : --kaona-mark. → le nombre trouve.
       highlight.clear(racine) les retire. */
    const PLIER = new RegExp('[' + String.fromCharCode(0x300) + '-' + String.fromCharCode(0x36f) + ']', 'g');
    const plier = (s) => s.normalize('NFD').replace(PLIER, '').toLowerCase();
    function highlightClear(racine) {
        if (!racine || !racine.querySelectorAll) return;
        const ms = racine.querySelectorAll('mark.kmark');
        if (!ms.length) return;
        ms.forEach((m) => m.replaceWith(D.createTextNode(m.textContent)));
        racine.normalize();
    }
    function highlight(racine, requete, o) {
        o = o || {};
        if (!racine) return 0;
        highlightClear(racine);
        const q = plier(String(requete == null ? '' : requete).trim());
        if (!q || q.length < (o.min || 1)) return 0;
        const tw = D.createTreeWalker(racine, NodeFilter.SHOW_TEXT, {
            acceptNode(n) {
                const p = n.parentElement;
                if (!p || p.closest('script, style, textarea, input, select, mark.kmark, [data-kaona-nohl]')) return NodeFilter.FILTER_REJECT;
                return n.nodeValue && n.nodeValue.trim() ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
            },
        });
        const noeuds = [];
        while (tw.nextNode()) noeuds.push(tw.currentNode);
        const marks = [], limite = o.limit || 200;
        for (const n of noeuds) {
            if (marks.length >= limite) break;
            const s = n.nodeValue;
            let f = '';
            const idx = [];
            for (let i = 0; i < s.length; i++) { const c = plier(s[i]); for (let j = 0; j < c.length; j++) { f += c[j]; idx.push(i); } }
            const coups = [];
            let de = 0, j;
            while ((j = f.indexOf(q, de)) >= 0 && marks.length + coups.length < limite) { coups.push([idx[j], idx[j + q.length - 1] + 1]); de = j + q.length; }
            const ici = [];
            for (let h = coups.length - 1; h >= 0; h--) {
                const [a, b] = coups[h];
                const milieu = n.splitText(a);
                milieu.splitText(b - a);
                const m = D.createElement('mark');
                m.className = 'kmark' + (o.className ? ' ' + o.className : '');
                const barre = D.createElement('span');
                barre.className = 'kmark__bar';
                barre.setAttribute('aria-hidden', 'true');
                milieu.replaceWith(m);
                m.append(barre, milieu);
                ici.unshift(m);
            }
            marks.push(...ici);
        }
        if (!calm() && !D.hidden) {
            const pas = o.stagger != null ? +o.stagger : 90, max = o.max != null ? +o.max : 24;
            marks.slice(0, max).forEach((m, k) => {
                m.firstChild.animate([{ transform: 'scaleX(0)' }, { transform: 'scaleX(1)' }], { duration: 500, delay: k * pas, easing: 'cubic-bezier(0.3, 1, 0.4, 1)', fill: 'backwards' });
            });
        }
        return marks.length;
    }

    /* ── undoBar : « Annuler » avec son compte a rebours (s6·a8) ─────────────────────────────────────────────────
       Une barre de verre en bas au centre : le texte de l'appli, un bouton (o.actionLabel), et un trait fin qui se vide
       jusqu'a la fin du delai (o.timeout, 5 s ; UNE animation CSS, l'etat qui dure). Survolee ou au focus, elle attend.
       Annuler → onUndo() (o.sound : cancel) ; le delai passe, Echap, ou une nouvelle barre → onCommit(). Une seule a la fois.
       → { el, undo(), commit(), close() } */
    let undoCur = null;
    function undoBar(opts) {
        const o = opts || {};
        if (!D.body) return { el: null, undo() {}, commit() {}, close() {} };
        if (undoCur) undoCur.commit();
        const el = D.createElement('div');
        el.className = 'kundo' + (o.className ? ' ' + o.className : '');
        el.setAttribute('role', 'group');
        if (o.label) el.setAttribute('aria-label', String(o.label));
        const t = D.createElement('p'); t.className = 'kundo__t'; t.textContent = String(o.text || '');
        const b = D.createElement('button'); b.type = 'button'; b.className = 'kundo__btn'; b.textContent = String(o.actionLabel || 'Undo');
        const fil = D.createElement('i'); fil.className = 'kundo__time'; fil.setAttribute('aria-hidden', 'true');
        const dit = D.createElement('p'); dit.className = 'ktoast-live'; dit.setAttribute('aria-live', 'polite');
        el.append(t, b, fil, dit);
        const ms = Math.max(1500, +o.timeout || 5000);
        el.style.setProperty('--ku-ms', ms + 'ms');
        let reste = ms, depart = Date.now(), minuterie = 0, fini = false, tenu = 0;
        const armer = () => { if (fini || tenu > 0 || D.hidden) return; depart = Date.now(); clearTimeout(minuterie); minuterie = setTimeout(commit, reste); el.classList.remove('is-held'); };
        const attendre = () => { if (fini) return; if (minuterie) { clearTimeout(minuterie); minuterie = 0; reste = Math.max(400, reste - (Date.now() - depart)); } el.classList.add('is-held'); };
        const tenir = () => { tenu++; attendre(); };
        const relacher = () => { tenu = Math.max(0, tenu - 1); armer(); };
        el.addEventListener('pointerenter', tenir);
        el.addEventListener('pointerleave', relacher);
        el.addEventListener('focusin', tenir);
        el.addEventListener('focusout', relacher);
        const surVue = () => { if (D.hidden) attendre(); else armer(); };
        D.addEventListener('visibilitychange', surVue);
        el.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !e.defaultPrevented) { e.preventDefault(); commit(); } });
        b.addEventListener('click', () => undo());
        function fermer() {
            fini = true;
            clearTimeout(minuterie);
            D.removeEventListener('visibilitychange', surVue);
            if (undoCur === api) undoCur = null;
            const focus = el.contains(D.activeElement);
            el.classList.remove('is-on');
            el.classList.add('is-leaving');
            if (focus) try { D.activeElement.blur(); } catch (e) { /* rien */ }
            setTimeout(() => el.remove(), calm() ? 0 : 240);
        }
        function undo() { if (fini) return; fermer(); sonner(o, 'cancel'); appeler(o.onUndo); }
        function commit() { if (fini) return; fermer(); appeler(o.onCommit); }
        const api = { el, undo, commit, close: commit };
        undoCur = api;
        D.body.appendChild(el);
        el.getBoundingClientRect();
        el.classList.add('is-on');
        setTimeout(() => { if (!fini) dit.textContent = t.textContent; }, 60);
        armer();
        return api;
    }

    /* ── enterFolder : le dossier dans lequel on entre (s15·g3, s4·a3) ───────────────────────────────────────────
       enterFolder(vue, changer, { from: dossier }) lit la place du dossier, appelle changer() (le nouveau contenu est la
       tout de suite), puis la vue grandit depuis le dossier en apparaissant (scale, 380 ms). { back: true } : la vue d'avant
       revient de plus pres, centree sur le dossier d'ou l'on sort (retenu, ou o.to). La vue doit couper ce qui deborde
       (overflow: hidden ou clip). o.sound : open / close. → ce que rend changer(). */
    const chemins = new WeakMap();
    function enterFolder(vue, changer, o) {
        o = o || {};
        if (!vue) return appeler(changer);
        const anime = !calm() && !D.hidden && vue.getClientRects().length > 0;
        const pile = chemins.get(vue) || [];
        chemins.set(vue, pile);
        let p = null;
        if (anime && !o.back) {
            const vr = vue.getBoundingClientRect();
            if (o.from) {
                const c = centreDe(o.from);
                const w = o.from.getBoundingClientRect ? o.from.getBoundingClientRect().width : vr.width * 0.3;
                p = { x: c.x - vr.left, y: c.y - vr.top, k: Math.max(0.15, Math.min(0.6, w / Math.max(1, vr.width))) };
            } else p = { x: vr.width / 2, y: vr.height / 2, k: 0.3 };
        }
        const r = appeler(changer);
        sonner(o, o.back ? 'close' : 'open');
        if (!o.back) { pile.push(p); if (!anime) return r; }
        else {
            const garde = pile.pop();
            if (!anime) return r;
            p = garde;
            const vers = typeof o.to === 'function' ? appeler(o.to) : o.to;
            if (vers) { const vr = vue.getBoundingClientRect(), c = centreDe(vers); p = { x: c.x - vr.left, y: c.y - vr.top }; }
            if (!p) { const vr = vue.getBoundingClientRect(); p = { x: vr.width / 2, y: vr.height / 2 }; }
        }
        const og = `${p.x.toFixed(1)}px ${p.y.toFixed(1)}px`;
        if (!o.back) vue.animate([{ opacity: 0, scale: String(p.k), transformOrigin: og }, { opacity: 1, scale: '1', transformOrigin: og }], { duration: 380, easing: 'cubic-bezier(0.3, 1.1, 0.4, 1)' });
        else vue.animate([{ opacity: 0, scale: '1.2', transformOrigin: og }, { opacity: 1, scale: '1', transformOrigin: og }], { duration: 340, easing: 'cubic-bezier(0.3, 1.1, 0.4, 1)' });
        return r;
    }

    /* ── slide : le contenu qui arrive du cote ou l'on va (s4·a4 les pages, s6·b5 les rubriques des reglages,
       s2·m3 suivant / precedent) ──────────────────────────────────────────────────────────────────────────────
       slide(el, changer, { dir: 1 | -1 }) : changer() d'abord, puis el arrive de 24 px du cote ou l'on va, en apparaissant
       (300 ms). dir 1 : on avance (de la droite, de la gauche en arabe) ; axis 'y' : de bas en haut. → ce que rend changer(). */
    function slide(el, changer, o) {
        o = o || {};
        const r = appeler(changer);
        if (!peut(el)) return r;
        let dir = +o.dir < 0 ? -1 : 1;
        const d = o.distance != null ? +o.distance : 24, axe = o.axis === 'y' ? 'y' : 'x';
        if (axe === 'x' && rtl()) dir = -dir;
        el.animate([{ opacity: 0, translate: axe === 'x' ? `${dir * d}px 0` : `0 ${dir * d}px` }, { opacity: 1, translate: '0 0' }],
            { duration: o.duration || 300, easing: 'cubic-bezier(0.2, 0.8, 0.2, 1)' });
        return r;
    }

    /* ── dissolve : supprimer (s15·m2 la mosaique qui se defait, s15·g4 la corbeille qui s'enfonce, s7·f1 la bulle qui
       eclate) ────────────────────────────────────────────────────────────────────────────────────────────────
       mode 'tiles' : les tuiles de el ([data-kaona-tile], ou o.tiles) s'ecartent chacune vers son coin en s'effacant
       (460 ms, 40 ms d'ecart), le reste s'efface. mode 'sink' : el (ou une liste) s'enfonce en s'effacant, rangee par rangee
       (520 ms ; o.stagger). mode 'pop' (par defaut) : el gonfle d'un rien et s'efface (320 ms). Puis puis() : l'appli
       retire el (et peut appeler flip pour refermer la liste). o.sound : close. → true si anime. */
    function dissolve(cible, puis, o) {
        o = o || {};
        const liste = cible instanceof Element ? [cible] : Array.from(cible || []);
        const els = liste.filter((x) => x && peut(x));
        sonner(o, 'close');
        if (!els.length) { appeler(puis); return false; }
        let mode = o.mode === 'tiles' || o.mode === 'sink' ? o.mode : 'pop';
        const anims = [];
        const pas = o.stagger != null ? +o.stagger : 50;
        if (mode === 'tiles') {
            const el = els[0];
            const tuiles = o.tiles ? Array.from(o.tiles) : Array.from(el.querySelectorAll('[data-kaona-tile]'));
            if (tuiles.length) {
                const r = el.getBoundingClientRect();
                const rects = tuiles.map((t) => t.getBoundingClientRect());
                const cx = rects.reduce((s, x) => s + x.left + x.width / 2, 0) / rects.length;
                const cy = rects.reduce((s, x) => s + x.top + x.height / 2, 0) / rects.length;
                const ecart = Math.max(8, Math.min(28, Math.min(r.width, r.height) * 0.4));
                tuiles.forEach((t, i) => {
                    const tr = rects[i];
                    const sx = Math.sign(tr.left + tr.width / 2 - cx) || (i % 2 ? 1 : -1), sy = Math.sign(tr.top + tr.height / 2 - cy) || (i < 2 ? -1 : 1);
                    anims.push(t.animate([{ translate: '0 0', rotate: '0deg', scale: '1', opacity: 1 }, { translate: `${(sx * ecart).toFixed(1)}px ${(sy * ecart * 0.9).toFixed(1)}px`, rotate: `${sx * sy * 16}deg`, scale: '0.7', opacity: 0 }],
                        { duration: 460, delay: i * 40, easing: 'cubic-bezier(0.4, 0, 0.6, 1)', fill: 'forwards' }));
                });
                for (const c of el.children) if (!tuiles.some((t) => c === t || c.contains(t))) anims.push(c.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 280, delay: 180, fill: 'forwards' }));
            } else mode = 'pop';
        }
        if (mode === 'sink') els.forEach((x, i) => anims.push(x.animate([{ translate: '0 0', scale: '1', opacity: 1 }, { translate: '0 26px', scale: '0.86', opacity: 0 }],
            { duration: 520, delay: i * pas, easing: 'cubic-bezier(0.5, 0, 0.75, 0)', fill: 'forwards' })));
        if (mode === 'pop') els.forEach((x, i) => anims.push(x.animate([{ scale: '1', opacity: 1 }, { scale: '1.06', opacity: 1, offset: 0.3 }, { scale: '0.6', opacity: 0 }],
            { duration: 320, delay: i * pas, easing: 'ease-in', fill: 'forwards' })));
        let fait = false;
        const fin = () => { if (fait) return; fait = true; appeler(puis); anims.forEach((a) => { try { a.cancel(); } catch (e) { /* rien */ } }); };
        Promise.all(anims.map((a) => a.finished)).then(fin, fin);
        return true;
    }

    like.icon = likeIcon;
    playPause.icon = ppIcon;
    highlight.clear = highlightClear;

    G.KaonaMotion = {
        version: VERSION,
        calm,
        swap,
        ring: { create: ringCreate },
        check, drawCheck,
        shake, invalid, valid,
        flash,
        flip, leave,
        closeShrink, openGrow,
        toast, toasts,
        select: { create: selectCreate, enhance: selectEnhance },
        // 1.2.0
        bump, counter,
        like, flyTo,
        playPause,
        volume: { create: volumeCreate },
        hud: { show: hudShow, hide: hudHide },
        pill,
        toggle: { create: toggleCreate, enhance: toggleEnhance },
        themeRipple,
        confirm,
        cascade, highlight,
        undoBar,
        enterFolder, slide,
        dissolve,
    };
})();
