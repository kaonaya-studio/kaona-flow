/* Kaona Sons, le bloc de reglages 1.3.0 (optionnel) : « Interface sounds » et, en dessous, un interrupteur par type.
   A copier avec kaona-sons.js (1.1.0 ou plus) dans vendor/kaona-kit/1.3.0/, et a charger APRES lui (et apres
   kaona-motion.js pour les interrupteurs du kit ; sans lui, de vraies cases a cocher, qui marchent pareil).
   Aucun texte dedans : les libelles viennent de l'appli (son i18n). Aucun style en ligne, aucun gestionnaire en attribut :
   il passe une CSP stricte (script-src 'self'; style-src 'self'). Sa mise en page : les classes .ksons* de kaona-motion.css.

   Usage :
     const bloc = KaonaSons.reglages(document.getElementById('sounds'), {
         labels: {
             title: 'Interface sounds',                 l'interrupteur general (obligatoire)
             desc: 'Short sounds for clicks, ...',      la phrase sous le titre (facultatif)
             types: 'Sound types',                      le titre de la liste des types (facultatif ; sinon le titre)
             groups: { hover: 'Hover (mouse over)', click: 'Clicks', toggles: 'Switches on / off',
                       notify: 'Notifications and messages', feedback: 'Done, copy, cancel, error',
                       windows: 'Windows, drops, capture' },
             extras: 'Dictation',                       le titre des interrupteurs propres a l'appli (facultatif)
         },
         groupes: ['click', 'toggles', 'notify', 'feedback', 'windows'],   facultatif : les types montres, dans cet ordre
                                                       (un telephone, une TV : sans 'hover') ; par defaut les six
         extras: [{ id: 'dict-start', label: 'Dictation starts', son: 'toggle-on' }],
                                                       facultatif : des sons propres a l'appli, chacun son interrupteur,
                                                       retenus dans la meme cle ; l'appli les joue par jouerBrut()
         onChange: (etat) => {},                       facultatif : { coupe, groupes } apres chaque changement
     });
     → { el, refresh(), destroy() } (null si host manque ou si kaona-sons.js est plus ancien que 1.1.0)

   Le comportement (celui de Kaona Flow) :
     - general eteint : tout se tait (KaonaSons.couper(true)) et la liste des types se cache ; rallume : le son
       toggle-on, et la liste revient avec ses reglages d'avant ;
     - un type rallume joue son premier son, pour qu'on l'entende ; eteint, il se tait ;
     - un changement fait ailleurs (une autre fenetre, l'appli) remet le bloc a jour (l'evenement 'kaona-sons'). */
(function () {
    'use strict';
    const G = globalThis;
    const S = G.KaonaSons;
    if (!S || typeof S.groupes !== 'function' || S.reglages) return;
    let numero = 0;

    function reglages(host, opts) {
        const D = G.document;
        if (!D || !host || !host.appendChild) return null;
        const o = opts || {};
        const L = o.labels || {};
        const textes = L.groups || {};
        const M = G.KaonaMotion;
        const n = ++numero;
        const tous = S.groupes();
        const voulus = Array.isArray(o.groupes) ? o.groupes.map(String) : tous.map((g) => g.id);
        const groupes = voulus.map((id) => tous.find((g) => g.id === id)).filter(Boolean);
        const extras = (Array.isArray(o.extras) ? o.extras : []).filter((x) => x && x.id);
        const lignes = [];   // { input, lire() → coche ? }

        const el = D.createElement('div');
        el.className = 'ksons';

        // une ligne : le libelle (label for) et la case, habillee par le kit s'il est la
        function ligne(parent, id, titre, desc, lire, changer, classe) {
            const r = D.createElement('div');
            r.className = 'ksons__ligne' + (classe ? ' ' + classe : '');
            if (id) r.setAttribute('data-groupe', id);
            const lab = D.createElement('label');
            lab.className = 'ksons__texte';
            const input = D.createElement('input');
            input.type = 'checkbox';
            input.id = 'ksons-' + n + '-' + (id || 'tout');
            lab.htmlFor = input.id;
            const t = D.createElement('span');
            t.className = 'ksons__titre';
            t.textContent = titre == null ? '' : String(titre);
            lab.appendChild(t);
            if (desc) {
                const d = D.createElement('span');
                d.className = 'ksons__desc';
                d.textContent = String(desc);
                lab.appendChild(d);
            }
            input.checked = !!lire();
            r.append(lab, input);
            parent.appendChild(r);
            input.addEventListener('change', () => { changer(input.checked); apres(); });
            const enr = { input, lire, titre: t.textContent, habille: null };
            lignes.push(enr);
            return enr;
        }

        const general = ligne(el, '', L.title, L.desc, () => !S.couper(), (on) => {
            S.couper(!on);
            if (on) S.jouer('toggle-on');
        }, 'ksons__ligne--general');

        const types = D.createElement('div');
        types.className = 'ksons__types';
        types.setAttribute('role', 'group');
        if (L.types) {
            const h = D.createElement('div');
            h.className = 'ksons__soustitre';
            h.id = 'ksons-' + n + '-types';
            h.textContent = String(L.types);
            types.appendChild(h);
            types.setAttribute('aria-labelledby', h.id);
        } else if (L.title) types.setAttribute('aria-label', String(L.title));
        el.appendChild(types);
        groupes.forEach((g) => {
            ligne(types, g.id, textes[g.id] || g.id, '', () => !S.groupeCoupe(g.id), (on) => {
                S.couperGroupe(g.id, !on);
                if (on) S.jouer(g.sons[0]);
            });
        });
        if (extras.length) {
            if (L.extras) {
                const h = D.createElement('div');
                h.className = 'ksons__soustitre';
                h.textContent = String(L.extras);
                types.appendChild(h);
            }
            extras.forEach((x) => {
                const id = String(x.id);
                ligne(types, id, x.label || id, '', () => !S.groupeCoupe(id), (on) => {
                    S.couperGroupe(id, !on);
                    if (on && x.son) S.jouerBrut(String(x.son));
                });
            });
        }
        host.appendChild(el);

        // les interrupteurs du kit (sans leur son : le bloc joue le sien apres avoir change l'etat, jamais avant)
        if (M && M.toggle && typeof M.toggle.enhance === 'function') {
            // le nom de l'interrupteur : le titre de sa ligne seulement (sans la phrase dessous)
            lignes.forEach((l) => { l.habille = M.toggle.enhance(l.input, { label: l.titre, sound: false }); });
        }

        function refresh() {
            lignes.forEach((l) => {
                const v = !!l.lire();
                if (l.input.checked !== v) l.input.checked = v;
                if (l.habille) l.habille.set(v);
            });
            types.hidden = !general.input.checked;
        }
        function apres() {
            refresh();
            if (typeof o.onChange === 'function') {
                try { o.onChange({ coupe: S.couper(), groupes: S.groupes().filter((g) => g.coupe).map((g) => g.id) }); } catch (e) { /* l'appli */ }
            }
        }
        const surEvenement = () => refresh();
        if (typeof G.addEventListener === 'function') G.addEventListener('kaona-sons', surEvenement);
        refresh();

        return {
            el,
            refresh,
            destroy() {
                if (typeof G.removeEventListener === 'function') G.removeEventListener('kaona-sons', surEvenement);
                lignes.forEach((l) => { if (l.habille) l.habille.destroy(); });
                el.remove();
            },
        };
    }

    S.reglages = reglages;
})();
