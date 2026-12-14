# Code d'autres auteurs

La licence de ce dépôt ([FSL-1.1-ALv2](LICENSE.md)) couvre le code de Kaona Flow. Les éléments ci-dessous
viennent d'autres auteurs et gardent leur propre licence.

| Élément | Où | Licence |
| --- | --- | --- |
| Capture du micro dans le clavier iOS, adaptée de Hex (Christopher Langton) | `apps/ios/KaonaSpeechKeyboard/KaonaDirectKeyboardDictationEngine.swift` (notice complète en tête du fichier) | MIT |
| Police Inter | `apps/desktop/src/assets/fonts/` (voir `OFL.txt`) | SIL Open Font License 1.1 |
| Gradle Wrapper | `apps/android/gradlew`, `apps/android/gradlew.bat`, `apps/android/gradle/wrapper/` | Apache 2.0 |
| `uv` (Astral), joint aux installateurs pour installer le Python du moteur | téléchargé par `installer/build_win_release.ps1`, `installer/build_linux_release.sh`, `apps/macos/build_full_app.sh` (version figée) ; <https://github.com/astral-sh/uv> | MIT ou Apache 2.0, au choix |
| Modèle de débruitage GTCRN (Xiaobin Rong et al.), version ONNX `gtcrn_simple.onnx` publiée par sherpa-onnx | téléchargé au premier usage du filtre « Studio Voice » (`engine/audio/studio_voice.py`) ; <https://github.com/Xiaobin-Rong/gtcrn>, <https://github.com/k2-fsa/sherpa-onnx> | MIT (GTCRN) ; Apache 2.0 (sherpa-onnx) |

Les dépendances installées par `npm`, `pip` ou Gradle ne sont pas recopiées dans le
dépôt ; chacune garde sa licence.

À noter : la synthèse vocale (`kokoro-onnx`) fait installer par `uv`, chez l'utilisateur, `phonemizer` et
`espeakng-loader`, sous GPL-3.0. Ils ne sont pas fournis par ce dépôt ni joints aux installateurs ;
ils sont téléchargés depuis PyPI au premier lancement, d'après les fichiers `engine/*requirements.lock.txt`.

---

# Third-party code

The repository license covers Kaona Flow's own code. The items above come from other authors and keep
their own licenses: an iOS keyboard microphone capture adapted from Hex (MIT), the Inter font (SIL OFL 1.1)
the Gradle Wrapper (Apache 2.0), `uv` bundled with the installers (MIT or Apache 2.0) and the GTCRN
noise-reduction model downloaded on first use (MIT; ONNX conversion by sherpa-onnx, Apache 2.0). Dependencies installed by package managers are not copied here. The speech synthesis (`kokoro-onnx`) has `uv` install `phonemizer` and `espeakng-loader`
(GPL-3.0) on the user's machine, downloaded from PyPI on first launch: they are neither in this repository nor
in the installers.
