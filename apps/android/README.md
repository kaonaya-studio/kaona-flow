# Kaona Speech — Android (`fr.lucasmoreau.kaonaspeech` · v2.4.0)

Production Android application for **Kaona Speech**, featuring a **Draggable Floating Overlay Dictation Bubble** that injects voice transcriptions directly into the active cursor of **any Android app** (WhatsApp, Discord, Slack, Messages, Chrome, Notes) **without closing or replacing your favorite keyboard**.

---

## Key Capabilities

1. **Draggable Floating Overlay Dictation Bubble (`KaonaOverlayBubbleService`)**
   - Uses `TYPE_APPLICATION_OVERLAY` with `FLAG_NOT_FOCUSABLE` so tapping the floating Kaona Orb **never steals focus or closes Gboard / Samsung Keyboard / SwiftKey**.
   - **Collapsed Idle Orb (`~54dp`)**: Smooth drag anywhere on screen with magnetic edge-snap animation (`ValueAnimator`) and persistent screen position.
   - **Expanded Live Capsule**: Animated Kaona Orb + Target App chip (e.g. `WhatsApp`) + live timer + **16-bar real-time voice spectrum (`WaveformBarsView`)** + tactile **Stop (`■`)** & **Cancel (`✕`)** controls.
   - **Post-Dictation Auto-Learn Toast (`12s`)**: Automatically detects when you edit a proper noun or URL within 45s of dictating and surfaces a 1-tap `📖 orig → corr [+ Dico] [✕]` learning bar.

2. **Universal Direct Cursor Text Injector (`KaonaAccessibilityInjectorService`)**
   - Splices dictated text directly at the current cursor selection via `ACTION_SET_TEXT` + `ACTION_SET_SELECTION` (handling empty hint-text placeholders cleanly via `isShowingHintText`).
   - Automatic `ClipboardManager` + `ACTION_PASTE` fallback (restoring your previous clipboard after `600 ms`) for WebViews and canvas editors, or clean clipboard copy if no text box is focused.

3. **Triple Transcription Routing (`KaonaSpeechEngine`)**
   - **PC ContinuityMic Gateway (`http://<host>:18766`)**: Streams 16 kHz WAV over LAN / VPN (`X-Kaona-Mobile-Token`) to your desktop Whisper GPU (`android_cursor`, `inject_pc`, or `save_note`).
   - **Autonomous Mobile Cloud AI**: Direct on-the-go transcription via **Gemini 2.5 Flash**, **Groq Whisper (`whisper-large-v3-turbo`)**, or **OpenAI Whisper (`whisper-1`)** with automatic 1.5s failover in `Hybrid Auto` mode.
   - **🔒 100% Strict Local Mode**: Blocks all external internet cloud calls; restricts dictation strictly to RFC1918 LAN / VPN ContinuityMic PC or Android's offline on-device `SpeechRecognizer`.

4. **Kaona ID Cloud Sync & Bubble Appearance Studio**
   - Passwordless Magic Link sign-in (the address set in `kaona.apiUrl`, e.g. `https://api.example.com`) syncing dictionary, voice snippets, notes, history, API keys, and **automatic ContinuityMic PC pairing** (`kaonaspeech://pair?...` deep link also supported).
   - **5 Surface Materials** (`Deep OLED`, `Dark Studio`, `Glassmorphism`, `Translucent Air`, `Frosted Light`), `20%–100%` opacity, **6 Accent Palettes**, ambient halo glow, `.kaona-backup` JSON export/import, **15 official Kaona languages** (`kaona:locale` with automatic OS detection, English fallback, and Arabic RTL), and centralized bug reporting to the Kaona team.

---

## Build & Install Instructions

### Prerequisites
- **JDK 17 or 21** (e.g. Android Studio's bundled `jbr`)
- **Android SDK Platform 35** (`compileSdk = 35`, `minSdk = 26`, `targetSdk = 35`)

### Local configuration

The repository holds no service address. Copy `local.properties.example` to `local.properties` (ignored by git) and set
`kaona.apiUrl` (Kaona ID account server) and `kaona.relayUrl` (share / bug-report relay), https origins only. They can also
come from the `KAONA_API` and `KAONA_RELAY_URL` environment variables. A missing or invalid address turns the feature off:
nothing is sent.

### Option A — Command Line (`gradlew`)

```bash
cd apps/android

# macOS / Linux
./gradlew assembleDebug

# Windows PowerShell
.\gradlew.bat assembleDebug
```

The compiled debug APK is generated at:
```text
apps/android/app/build/outputs/apk/debug/app-debug.apk
```

Install onto a connected Android phone (USB debugging or Wireless debugging enabled):
```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

### Option B — Android Studio
1. Open **Android Studio** → **Open** → select `apps/android`.
2. Let Gradle sync complete (zero proprietary dependencies required — pure Android SDK).
3. Click **Run (`▶`)** to deploy `fr.lucasmoreau.kaonaspeech` to your device or emulator.

---

## First-Run Setup on Android
1. Open **Kaona Speech** → **Tab 1 (Bubble & Dictate)**.
2. Tap **Enable** next to:
   - **Microphone** (16 kHz voice capture)
   - **Floating Bubble Overlay** (*Display over other apps*)
   - **Direct Cursor Injection** (*Accessibility → Installed apps → Kaona Speech — Direct Cursor Dictation*)
3. Tap **◉ Launch Floating Bubble** — open WhatsApp, Messages, Slack, or Chrome, tap any text input so your normal keyboard appears, and tap the floating **Kaona Orb** to dictate!
