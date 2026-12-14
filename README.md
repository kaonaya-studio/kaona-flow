<p align="center">
  <img src="apps/desktop/electron/icon.png" alt="Kaona Flow" width="112" height="112">
</p>

<h1 align="center">Kaona Flow</h1>

<p align="center">
  Dictez partout où vous écrivez : votre voix devient un texte propre, tapé directement sous le curseur.
</p>

<p align="center">
  <img alt="Windows | macOS | Ubuntu | iOS | Android" src="https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Ubuntu%20%7C%20iOS%20%7C%20Android-2b2b2b?style=flat-square">
  <img alt="Electron + React" src="https://img.shields.io/badge/desktop-electron%20%2B%20react-2b2b2b?style=flat-square">
  <img alt="Swift + Kotlin" src="https://img.shields.io/badge/mobile-swift%20%2B%20kotlin-2b2b2b?style=flat-square">
  <img alt="Python" src="https://img.shields.io/badge/engine-python-2b2b2b?style=flat-square">
  <a href="LICENSE.md"><img alt="Licence FSL-1.1-ALv2" src="https://img.shields.io/badge/license-FSL--1.1--ALv2-2b2b2b?style=flat-square"></a>
</p>

<p align="center">
  <a href="https://kaona.lucasmoreau.fr/kaona-flow"><b>Télécharger</b></a> ·
  <a href="#compiler-depuis-le-code">Compiler</a> ·
  <a href="#english">English</a>
</p>

| Rédiger une réponse | Un style par appli | Réglages |
| --- | --- | --- |
| ![Réponse à un e-mail dictée, avec le ton choisi](docs/screenshots/rediger-une-reponse.webp) | ![Ponctuation et ton adaptés à la fenêtre active](docs/screenshots/styles-par-appli.webp) | ![Langue, apparence et thèmes](docs/screenshots/parametres.webp) |

<sub>Captures prises avec des données de démonstration.</sub>

---

## Ce qu'elle fait

- **Dicte sous le curseur** : maintenez une touche, parlez, relâchez. Le texte arrive dans l'appli ouverte, sans copier-coller.
- **Nettoie ce que vous dites** : hésitations, répétitions et ponctuation corrigées, listes et sauts de ligne mis en forme.
- **S'adapte à l'appli** : un ton pour le code, un autre pour la messagerie ou les e-mails, choisi selon la fenêtre active.
- **Réécrit ou traduit une sélection** à la voix, et rédige une réponse à un e-mail dans le ton voulu.
- **Transcrit réunions et fichiers** : plusieurs voix, résumé, sous-titres `.srt`, `.vtt` et `.ass`.
- **Clavier mobile** sur iOS et Android, avec une bulle de dictée flottante sur Android.
- **Presse-papiers universel** : envoyez un texte ou un fichier d'un appareil à l'autre sur le réseau local, ou par un lien.
- **Local d'abord** : la transcription tourne sur votre machine ; un mode strict coupe tout accès au réseau. Le compte Kaona ID est facultatif.

## Installer

Téléchargez la dernière version sur **[kaona.lucasmoreau.fr/kaona-flow](https://kaona.lucasmoreau.fr/kaona-flow)**.

## Compiler depuis le code

```bash
git clone https://github.com/kaonaya-studio/kaona-flow.git
cd kaona-flow
python -m venv engine/.venv && engine/.venv/Scripts/pip install -r engine/requirements.txt
cd apps/desktop && npm ci && npm run dev
```

Il faut Node.js 22 et Python 3.12. Le moteur de dictée (`engine/`) tourne en local ; sur macOS et Ubuntu, le
chemin du Python est `engine/.venv/bin/`. Les applis mobiles se compilent avec Xcode (`apps/ios/`) et
Android Studio (`apps/android/`).

| Commande (dans `apps/desktop`) | Rôle |
| --- | --- |
| `npm run dev` | Lance l'appli de bureau en développement |
| `npm test` | Vérifications du bureau (raccourcis, paquet, presse-papiers, mises à jour) |
| `npm run build` | Construit l'interface |
| `npm run dist:win` | Installateur Windows |
| `npm run dist:mac` | Appli macOS |
| `npm run dist:linux` | Paquet Ubuntu (`.deb`) |

Tests du moteur, depuis la racine : `python -m unittest discover -s engine/tests -t .`

Avant de commiter, un crochet facultatif lance gitleaks sur ce qui est indexé : `sh scripts/gitleaks-pre-commit.sh --install` (la CI fait le même contrôle de toute façon).

## Licence

[Functional Source License 1.1, Apache 2.0 Future License](LICENSE.md) (`FSL-1.1-ALv2`). Vous pouvez lire,
compiler, modifier et utiliser le code, chez vous comme au travail, mais pas pour en faire un produit
concurrent. Deux ans après sa sortie, chaque version passe sous Apache 2.0.

Le nom et le logo « Kaona » ne sont pas couverts par cette licence. Code d'autres auteurs :
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Failles de sécurité : [SECURITY.md](SECURITY.md).

---

## English

**Kaona Flow** turns your voice into clean text, typed straight at the cursor in whatever app you are using.

- Hold a key, speak, release: the text lands in the active app.
- Fillers, repeats and punctuation are fixed; lists and line breaks are formatted.
- A different tone per app (code, chat, e-mail), picked from the active window.
- Rewrite or translate a selection by voice, or draft a reply to an e-mail.
- Meeting and file transcription with several speakers, summaries and `.srt` / `.vtt` / `.ass` subtitles.
- Mobile keyboards for iOS and Android, and a universal clipboard across your devices.
- Local first: transcription runs on your machine, and a strict mode cuts all network access.

Download it from [kaona.lucasmoreau.fr/kaona-flow](https://kaona.lucasmoreau.fr/kaona-flow), or build it
from source (Node.js 22, Python 3.12) as shown above.

Licensed under the [Functional Source License 1.1, Apache 2.0 Future License](LICENSE.md): free to use,
modify and run, but not to build a competing product. Each release becomes Apache 2.0 two years after it
ships. The Kaona name and logo are not licensed.
