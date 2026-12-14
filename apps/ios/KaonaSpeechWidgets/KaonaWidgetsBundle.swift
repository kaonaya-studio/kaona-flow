import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Widget Bundle Entry Point
@main
struct KaonaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        KaonaDictationLiveActivity()
        KaonaQuickLaunchWidget()
        if #available(iOS 18.0, *) {
            KaonaDictateControlWidget()
            KaonaVoiceNoteControlWidget()
        }
    }
}

// MARK: - Shared URLs, Palette & 15-Language Widget Strings
private enum KaonaWidgetURLs {
    static let startFlowSession = URL(string: "kaonaspeech://start-flow-session")!
    static let newVoiceNote = URL(string: "kaonaspeech://new-voice-note")!
}

private enum KaonaWidgetPalette {
    static let bannerBackground = Color(red: 0.06, green: 0.07, blue: 0.08)
    static let cardGradientTop = Color(red: 0.07, green: 0.08, blue: 0.10)
    static let cardGradientBottom = Color(red: 0.04, green: 0.05, blue: 0.06)
    static let glassFill = Color.white.opacity(0.07)
    static let glassStroke = Color.white.opacity(0.12)

    static let teal = Color(red: 0.56, green: 0.90, blue: 0.84)
    static let emerald = Color(red: 0.30, green: 0.88, blue: 0.66)
    static let coral = Color(red: 0.98, green: 0.38, blue: 0.40)
    static let violet = Color(red: 0.69, green: 0.57, blue: 0.98)
    static let sky = Color(red: 0.38, green: 0.78, blue: 0.98)
    static let mutedText = Color.white.opacity(0.66)

    static func normalizedPhase(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "processing" { return "cleanup" }
        return lower.isEmpty ? "standby" : lower
    }

    static func accentColor(for rawPhase: String) -> Color {
        switch normalizedPhase(rawPhase) {
        case "listening":
            return coral
        case "cleanup":
            return violet
        case "continuity":
            return sky
        case "injected":
            return emerald
        default:
            return teal
        }
    }

    static func dotColor(for rawPhase: String) -> Color {
        switch normalizedPhase(rawPhase) {
        case "listening":
            return coral
        case "cleanup":
            return violet
        case "continuity":
            return sky
        default:
            return emerald
        }
    }
}

private enum KaonaWidgetStrings {
    static func phaseBadge(for rawPhase: String, isVoiceNote: Bool, lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch KaonaWidgetPalette.normalizedPhase(rawPhase) {
        case "listening":
            if isVoiceNote {
                return voiceNoteListeningBadge(lang)
            }
            return listeningBadge(lang)
        case "cleanup":
            return KaonaL10n.aiCleanupPrompt(lang)
        case "continuity":
            return continuityBadge(lang)
        case "injected":
            return injectedBadge(lang)
        default:
            return standbyBadge(lang)
        }
    }

    static func listeningBadge(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .en: return "Listening…"
        case .fr: return "Écoute…"
        case .es: return "Escuchando…"
        case .de: return "Hört zu…"
        case .it: return "Ascolto…"
        case .pt: return "Ouvindo…"
        case .nl: return "Luisteren…"
        case .pl: return "Słucham…"
        case .tr: return "Dinliyor…"
        case .ru: return "Слушаю…"
        case .ar: return "جارٍ الاستماع…"
        case .sv: return "Lyssnar…"
        case .ja: return "聞き取り中…"
        case .ko: return "듣는 중…"
        case .zh: return "正在聆听…"
        }
    }

    static func voiceNoteListeningBadge(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .en: return "Voice Note…"
        case .fr: return "Note vocale…"
        case .es: return "Nota de voz…"
        case .de: return "Sprachnotiz…"
        case .it: return "Nota vocale…"
        case .pt: return "Nota de voz…"
        case .nl: return "Spraaknotitie…"
        case .pl: return "Notatka…"
        case .tr: return "Sesli Not…"
        case .ru: return "Заметка…"
        case .ar: return "ملاحظة صوتية…"
        case .sv: return "Röstanteckning…"
        case .ja: return "音声メモ…"
        case .ko: return "음성 메모…"
        case .zh: return "语音笔记…"
        }
    }

    static func continuityBadge(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .en: return "PC Continuity"
        case .fr: return "Continuité PC"
        case .es: return "Continuidad PC"
        case .de: return "PC-Kontinuität"
        case .it: return "Continuità PC"
        case .pt: return "Continuidade PC"
        case .nl: return "PC-continuïteit"
        case .pl: return "Ciągłość PC"
        case .tr: return "PC Süreklilik"
        case .ru: return "Связь с ПК"
        case .ar: return "استمرارية الحاسوب"
        case .sv: return "PC-kontinuitet"
        case .ja: return "PC連携"
        case .ko: return "PC 연속성"
        case .zh: return "PC 连续互通"
        }
    }

    static func standbyBadge(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .en: return "Ready 0 ms"
        case .fr: return "Prêt 0 ms"
        case .es: return "Listo 0 ms"
        case .de: return "Bereit 0 ms"
        case .it: return "Pronto 0 ms"
        case .pt: return "Pronto 0 ms"
        case .nl: return "Klaar 0 ms"
        case .pl: return "Gotowy 0 ms"
        case .tr: return "Hazır 0 ms"
        case .ru: return "Готов 0 мс"
        case .ar: return "جاهز 0 مللي"
        case .sv: return "Redo 0 ms"
        case .ja: return "0ms 待機中"
        case .ko: return "0ms 대기 중"
        case .zh: return "0ms 就绪"
        }
    }

    static func injectedBadge(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .en: return "Inserted ✓"
        case .fr: return "Inséré ✓"
        case .es: return "Insertado ✓"
        case .de: return "Eingefügt ✓"
        case .it: return "Inserito ✓"
        case .pt: return "Inserido ✓"
        case .nl: return "Ingevoegd ✓"
        case .pl: return "Wstawiono ✓"
        case .tr: return "Eklendi ✓"
        case .ru: return "Вставлено ✓"
        case .ar: return "تم الإدراج ✓"
        case .sv: return "Infogad ✓"
        case .ja: return "挿入完了 ✓"
        case .ko: return "입력됨 ✓"
        case .zh: return "已插入 ✓"
        }
    }

    static func compactAILabel(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .fr, .es, .it, .pt: return "IA…"
        case .de: return "KI…"
        case .tr: return "YZ…"
        case .ru: return "ИИ…"
        case .ar: return "ذكاء…"
        default: return "AI…"
        }
    }

    static func fallbackPrompt(for rawPhase: String, lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch KaonaWidgetPalette.normalizedPhase(rawPhase) {
        case "listening":
            return KaonaL10n.speakNowPrompt(lang)
        case "cleanup":
            return KaonaL10n.aiCleanupPrompt(lang)
        case "continuity":
            switch lang {
            case .fr: return "Micro studio sans-fil iPhone → PC actif"
            case .es: return "Micrófono inalámbrico iPhone → PC activo"
            case .de: return "Drahtloses Mikrofon iPhone → PC aktiv"
            case .it: return "Microfono wireless iPhone → PC attivo"
            case .pt: return "Microfone sem fio iPhone → PC ativo"
            case .nl: return "Draadloze microfoon iPhone → PC actief"
            case .pl: return "Mikrofon bezprzewodowy iPhone → PC aktywny"
            case .tr: return "Kablosuz iPhone → PC mikrofonu aktif"
            case .ru: return "Беспроводной микрофон iPhone → ПК активен"
            case .ar: return "ميكروفون لاسلكي من iPhone إلى الحاسوب نشط"
            case .sv: return "Trådlös mikrofon iPhone → PC aktiv"
            case .ja: return "iPhone → PC ワイヤレスマイク接続中"
            case .ko: return "iPhone → PC 무선 마이크 활성"
            case .zh: return "iPhone → PC 无线麦克风已连接"
            default: return "Wireless studio mic iPhone → PC active"
            }
        case "injected":
            switch lang {
            case .fr: return "Dictée prête à être insérée au clavier"
            case .es: return "Dictado listo en el teclado Kaona"
            case .de: return "Diktat bereit zum Einfügen"
            case .it: return "Dettatura pronta nella tastiera"
            case .pt: return "Ditado pronto no teclado"
            case .nl: return "Dictaat klaar om in te voegen"
            case .pl: return "Dyktowanie gotowe do wstawienia"
            case .tr: return "Dikte klavyede hazır"
            case .ru: return "Диктовка готова к вставке"
            case .ar: return "الإملاء جاهز للإدراج في لوحة المفاتيح"
            case .sv: return "Diktat redo att infogas"
            case .ja: return "キーボードへの挿入準備が完了しました"
            case .ko: return "키보드에 입력할 준비가 되었습니다"
            case .zh: return "听写已就绪，可在键盘插入"
            default: return "Dictation ready in Kaona keyboard"
            }
        default:
            switch lang {
            case .fr: return "Micro clavier prêt en 0 ms • Touche Dicter"
            case .es: return "Micrófono listo en 0 ms • Toca Dictar"
            case .de: return "Tastatur-Mikro in 0 ms bereit • Tippe Diktieren"
            case .it: return "Microfono pronto in 0 ms • Tocca Detta"
            case .pt: return "Microfone pronto em 0 ms • Toque Ditar"
            case .nl: return "Microfoon in 0 ms klaar • Tik Dicteer"
            case .pl: return "Mikrofon gotowy w 0 ms • Dotknij Dyktuj"
            case .tr: return "0 ms hazır mikrofon • Dikte'ye dokunun"
            case .ru: return "Микрофон готов за 0 мс • Нажмите Диктовать"
            case .ar: return "ميكروفون لوحة المفاتيح جاهز في 0 مللي • اضغط إملاء"
            case .sv: return "Mikrofon redo på 0 ms • Tryck Diktera"
            case .ja: return "0msで即座に音声入力 • タップして開始"
            case .ko: return "0ms 즉시 음성 입력 준비 • 탭하여 시작"
            case .zh: return "0ms 极速语音输入就绪 • 轻点开始"
            default: return "0 ms keyboard mic armed • Tap Dictate anytime"
            }
        }
    }

    static func voiceNoteShort(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .en: return "Voice Note"
        case .fr: return "Note vocale"
        case .es: return "Nota de voz"
        case .de: return "Sprachnotiz"
        case .it: return "Nota vocale"
        case .pt: return "Nota de voz"
        case .nl: return "Notitie"
        case .pl: return "Notatka"
        case .tr: return "Sesli Not"
        case .ru: return "Заметка"
        case .ar: return "ملاحظة"
        case .sv: return "Anteckning"
        case .ja: return "音声メモ"
        case .ko: return "음성 메모"
        case .zh: return "语音笔记"
        }
    }

    static func sleepShort(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .en: return "Sleep"
        case .fr: return "Veille"
        case .es: return "Reposo"
        case .de: return "Ruhe"
        case .it: return "Pausa"
        case .pt: return "Repouso"
        case .nl: return "Slaap"
        case .pl: return "Uśpij"
        case .tr: return "Uyku"
        case .ru: return "Сон"
        case .ar: return "سكون"
        case .sv: return "Vila"
        case .ja: return "スリープ"
        case .ko: return "절전"
        case .zh: return "休眠"
        }
    }

    static func controlDictateTitle(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .fr: return "Dicter Kaona"
        case .es: return "Dictar Kaona"
        case .de: return "Kaona Diktat"
        case .it: return "Detta Kaona"
        case .pt: return "Ditar Kaona"
        case .nl: return "Kaona Dicteer"
        case .pl: return "Dyktuj Kaona"
        case .tr: return "Kaona Dikte"
        case .ru: return "Диктовка Kaona"
        case .ar: return "إملاء Kaona"
        case .sv: return "Kaona Diktera"
        case .ja: return "Kaona 音声入力"
        case .ko: return "Kaona 받아쓰기"
        case .zh: return "Kaona 语音输入"
        default: return "Kaona Dictate"
        }
    }

    static func controlDictateSubtitle(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .fr: return "Démarre instantanément la dictée vocale Kaona Flow."
        case .es: return "Inicia al instante el dictado por voz con Kaona Flow."
        case .de: return "Startet sofort die Spracheingabe mit Kaona Flow."
        default: return "Starts instant voice dictation with Kaona Flow."
        }
    }

    static func controlVoiceNoteSubtitle(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .fr: return "Enregistre une note vocale synchronisée via Kaona ID."
        case .es: return "Graba una nota de voz sincronizada con Kaona ID."
        case .de: return "Nimmt eine mit Kaona ID synchronisierte Sprachnotiz auf."
        default: return "Captures a synced Kaona Voice Note."
        }
    }

    static func quickWidgetDisplayName(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .fr: return "Kaona Accès Rapide"
        case .es: return "Acceso Rápido Kaona"
        case .de: return "Kaona Schnellstart"
        default: return "Kaona Quick Launch"
        }
    }

    static func quickWidgetDescription(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .fr: return "Lance une dictée 0 ms ou une note vocale depuis l’écran verrouillé ou d’accueil."
        case .es: return "Inicia dictado en 0 ms o una nota de voz desde la pantalla de bloqueo o inicio."
        case .de: return "Starte ein 0-ms-Diktat oder eine Sprachnotiz vom Sperr- oder Home-Bildschirm."
        default: return "Start 0 ms dictation or capture a voice note from your Lock Screen or Home Screen."
        }
    }

    static func emptyWidgetSnippet(_ lang: KaonaUILanguage = KaonaL10n.current) -> String {
        switch lang {
        case .fr: return "Prêt à dicter en 0 ms ou capturer une note"
        case .es: return "Listo para dictar en 0 ms o crear nota"
        case .de: return "Bereit für 0-ms-Diktat oder Sprachnotiz"
        case .it: return "Pronto a dettare in 0 ms o creare nota"
        case .pt: return "Pronto para ditar em 0 ms ou criar nota"
        case .nl: return "Klaar om te dicteren of notitie te maken"
        case .pl: return "Gotowy do dyktowania lub notatki"
        case .tr: return "0 ms dikte veya sesli not için hazır"
        case .ru: return "Готов к диктовке за 0 мс или заметке"
        case .ar: return "جاهز للإملاء الفوري أو تسجيل ملاحظة"
        case .sv: return "Redo för 0 ms diktat eller anteckning"
        case .ja: return "0ms音声入力・音声メモの準備完了"
        case .ko: return "0ms 받아쓰기 및 음성 메모 준비 완료"
        case .zh: return "0ms 听写与语音笔记已就绪"
        default: return "Ready for 0 ms dictation or voice note"
        }
    }
}

// MARK: - Reusable Orb & Audio Waveform Components
private struct KaonaWidgetOrbView: View {
    let size: CGFloat
    var fallbackTint: Color = KaonaWidgetPalette.teal

    var body: some View {
        if UIImage(named: "OrbSoft") != nil {
            Image("OrbSoft")
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else {
            Image(systemName: "waveform.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(fallbackTint)
        }
    }
}

private struct KaonaMiniAudioBarsView: View {
    let barCount: Int
    let audioLevel: Double
    let isActive: Bool
    let tint: Color
    var maxHeight: CGFloat = 16
    var barWidth: CGFloat = 2.6
    var spacing: CGFloat = 2.2

    private static let weights8: [Double] = [0.38, 0.68, 0.92, 0.60, 1.00, 0.76, 0.86, 0.44]
    private static let weights5: [Double] = [0.46, 0.86, 1.00, 0.78, 0.52]

    private func barHeight(at index: Int) -> CGFloat {
        let clamped = min(max(audioLevel, 0.06), 1.0)
        let weights = barCount == 5 ? Self.weights5 : Self.weights8
        let weight = weights[index % weights.count]
        let effective = isActive ? max(0.18, clamped * weight) : (0.18 + 0.08 * weight)
        return max(3.0, CGFloat(effective) * maxHeight)
    }

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { idx in
                Capsule(style: .continuous)
                    .fill(isActive ? tint : tint.opacity(0.45))
                    .frame(width: barWidth, height: barHeight(at: idx))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.18), value: audioLevel)
    }
}

// MARK: - Interactive Action Pill Row (Shared by Banner & Dynamic Island Expanded)
private struct KaonaLiveActionPillsRow: View {
    let phase: String
    let isVoiceNoteMode: Bool
    let lang: KaonaUILanguage
    var compact: Bool = false

    private var isListening: Bool {
        KaonaWidgetPalette.normalizedPhase(phase) == "listening"
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            // Primary Toggle Dictation / Finish Button
            Button(intent: KaonaLiveToggleDictationIntent()) {
                HStack(spacing: 5) {
                    Image(systemName: isListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: compact ? 10 : 11, weight: .bold))
                    Text(isListening ? KaonaL10n.finishButton(lang) : KaonaL10n.dictateButton(lang))
                        .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(isListening ? Color.white : Color.black.opacity(0.92))
                .frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 6 : 7.5)
                .padding(.horizontal, 8)
                .background(
                    Capsule(style: .continuous)
                        .fill(isListening ? KaonaWidgetPalette.coral : KaonaWidgetPalette.teal)
                )
            }
            .buttonStyle(.plain)

            // Quick Voice Note Button
            Button(intent: KaonaLiveVoiceNoteIntent()) {
                HStack(spacing: 4) {
                    Image(systemName: "note.text.badge.plus")
                        .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                    Text(KaonaWidgetStrings.voiceNoteShort(lang))
                        .font(.system(size: compact ? 11 : 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(isVoiceNoteMode && isListening ? KaonaWidgetPalette.teal : Color.white.opacity(0.92))
                .padding(.vertical, compact ? 6 : 7.5)
                .padding(.horizontal, compact ? 9 : 11)
                .background(
                    Capsule(style: .continuous)
                        .fill(KaonaWidgetPalette.glassFill)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    isVoiceNoteMode && isListening
                                        ? KaonaWidgetPalette.teal.opacity(0.55)
                                        : KaonaWidgetPalette.glassStroke,
                                    lineWidth: 0.8
                                )
                        )
                )
            }
            .buttonStyle(.plain)

            // Sleep Standby Button
            Button(intent: KaonaLiveSleepStandbyIntent()) {
                HStack(spacing: 4) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: compact ? 10 : 10.5, weight: .semibold))
                    Text(KaonaWidgetStrings.sleepShort(lang))
                        .font(.system(size: compact ? 11 : 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(KaonaWidgetPalette.mutedText)
                .padding(.vertical, compact ? 6 : 7.5)
                .padding(.horizontal, compact ? 8 : 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.8)
                        )
                )
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 1. Kaona Dictation Live Activity (Lock Screen Banner + Dynamic Island)
struct KaonaDictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KaonaDictationActivityAttributes.self) { context in
            KaonaLockScreenLiveBannerView(context: context)
                .activityBackgroundTint(KaonaWidgetPalette.bannerBackground)
                .activitySystemActionForegroundColor(KaonaWidgetPalette.teal)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    KaonaExpandedLeadingView(state: context.state)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    KaonaExpandedTrailingView(state: context.state)
                }
                DynamicIslandExpandedRegion(.center) {
                    KaonaExpandedCenterView(state: context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    KaonaExpandedBottomView(state: context.state)
                }
            } compactLeading: {
                KaonaCompactLeadingView(state: context.state)
            } compactTrailing: {
                KaonaCompactTrailingView(state: context.state)
            } minimal: {
                KaonaMinimalIslandView(state: context.state)
            }
            .widgetURL(KaonaWidgetURLs.startFlowSession)
            .keylineTint(KaonaWidgetPalette.accentColor(for: context.state.phase))
        }
    }
}

// MARK: - Lock Screen / Notification Center Banner View
private struct KaonaLockScreenLiveBannerView: View {
    let context: ActivityViewContext<KaonaDictationActivityAttributes>

    private var lang: KaonaUILanguage { KaonaL10n.current }
    private var normPhase: String { KaonaWidgetPalette.normalizedPhase(context.state.phase) }
    private var accent: Color { KaonaWidgetPalette.accentColor(for: normPhase) }
    private var isListeningOrContinuity: Bool { normPhase == "listening" || normPhase == "continuity" }

    private var snippetText: String {
        let trimmed = context.state.liveSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? KaonaWidgetStrings.fallbackPrompt(for: normPhase, lang: lang) : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top Row: Orb + Phase Badge + 8-Bar Audio Meter + Engine Pill / Timer
            HStack(spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    KaonaWidgetOrbView(size: 30, fallbackTint: accent)
                    Circle()
                        .fill(KaonaWidgetPalette.dotColor(for: normPhase))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(KaonaWidgetPalette.bannerBackground, lineWidth: 1.5))
                }

                // Phase Badge Pill
                HStack(spacing: 4) {
                    if normPhase == "cleanup" {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(accent)
                    } else if normPhase == "continuity" {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    Text(KaonaWidgetStrings.phaseBadge(for: normPhase, isVoiceNote: context.state.isVoiceNoteMode, lang: lang))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(accent.opacity(0.16))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(accent.opacity(0.42), lineWidth: 0.8)
                        )
                )

                Spacer(minLength: 4)

                // Animated 8-Bar Mini Audio Level Indicator
                KaonaMiniAudioBarsView(
                    barCount: 8,
                    audioLevel: context.state.audioLevel,
                    isActive: isListeningOrContinuity,
                    tint: accent,
                    maxHeight: 16,
                    barWidth: 2.5,
                    spacing: 2.0
                )

                if normPhase == "listening" {
                    Text(context.state.phaseStartedAt, style: .timer)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(KaonaWidgetPalette.coral)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 52, alignment: .trailing)
                }

                // Engine Badge Pill
                if !context.state.engineBadge.isEmpty {
                    Text(context.state.engineBadge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(KaonaWidgetPalette.teal)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.07))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.13), lineWidth: 0.7)
                                )
                        )
                }
            }

            // Middle Row: Live Transcript Snippet or Standby Prompt
            Text(snippetText)
                .font(.system(size: 13, weight: context.state.liveSnippet.isEmpty ? .regular : .medium))
                .foregroundStyle(
                    context.state.liveSnippet.isEmpty
                        ? KaonaWidgetPalette.mutedText
                        : Color.white.opacity(0.95)
                )
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Bottom Row: Interactive LiveActivityIntent Controls
            KaonaLiveActionPillsRow(
                phase: normPhase,
                isVoiceNoteMode: context.state.isVoiceNoteMode,
                lang: lang,
                compact: false
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(KaonaWidgetPalette.bannerBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(accent.opacity(0.22), lineWidth: 0.8)
                )
        )
        .environment(\.layoutDirection, lang.isRTL ? .rightToLeft : .leftToRight)
    }
}

// MARK: - Dynamic Island Region Views
private struct KaonaCompactLeadingView: View {
    let state: KaonaDictationActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 4) {
            KaonaWidgetOrbView(
                size: 18,
                fallbackTint: KaonaWidgetPalette.accentColor(for: state.phase)
            )
            Circle()
                .fill(KaonaWidgetPalette.dotColor(for: state.phase))
                .frame(width: 5.5, height: 5.5)
        }
        .padding(.leading, 2)
    }
}

private struct KaonaCompactTrailingView: View {
    let state: KaonaDictationActivityAttributes.ContentState

    private var normPhase: String { KaonaWidgetPalette.normalizedPhase(state.phase) }
    private var lang: KaonaUILanguage { KaonaL10n.current }

    var body: some View {
        switch normPhase {
        case "listening":
            KaonaMiniAudioBarsView(
                barCount: 5,
                audioLevel: state.audioLevel,
                isActive: true,
                tint: KaonaWidgetPalette.coral,
                maxHeight: 13,
                barWidth: 2.3,
                spacing: 1.8
            )
            .padding(.trailing, 2)
        case "cleanup":
            HStack(spacing: 2.5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .bold))
                Text(KaonaWidgetStrings.compactAILabel(lang))
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(KaonaWidgetPalette.violet)
            .padding(.trailing, 2)
        case "continuity":
            Text("PC")
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(KaonaWidgetPalette.sky)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(KaonaWidgetPalette.sky.opacity(0.18))
                )
        default:
            Text("0 ms")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(KaonaWidgetPalette.teal)
                .padding(.trailing, 2)
        }
    }
}

private struct KaonaMinimalIslandView: View {
    let state: KaonaDictationActivityAttributes.ContentState

    private var isListening: Bool {
        KaonaWidgetPalette.normalizedPhase(state.phase) == "listening"
    }

    var body: some View {
        if isListening {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(KaonaWidgetPalette.coral)
        } else {
            KaonaWidgetOrbView(
                size: 17,
                fallbackTint: KaonaWidgetPalette.teal
            )
        }
    }
}

private struct KaonaExpandedLeadingView: View {
    let state: KaonaDictationActivityAttributes.ContentState

    private var lang: KaonaUILanguage { KaonaL10n.current }
    private var normPhase: String { KaonaWidgetPalette.normalizedPhase(state.phase) }
    private var accent: Color { KaonaWidgetPalette.accentColor(for: normPhase) }

    var body: some View {
        HStack(spacing: 6) {
            KaonaWidgetOrbView(size: 22, fallbackTint: accent)
            Text(KaonaWidgetStrings.phaseBadge(for: normPhase, isVoiceNote: state.isVoiceNoteMode, lang: lang))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
        }
        .padding(.leading, 2)
    }
}

private struct KaonaExpandedTrailingView: View {
    let state: KaonaDictationActivityAttributes.ContentState

    private var normPhase: String { KaonaWidgetPalette.normalizedPhase(state.phase) }

    var body: some View {
        HStack(spacing: 5) {
            if normPhase == "listening" {
                Text(state.phaseStartedAt, style: .timer)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(KaonaWidgetPalette.coral)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 50, alignment: .trailing)
            }

            if !state.engineBadge.isEmpty {
                Text(state.engineBadge)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(KaonaWidgetPalette.teal)
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.09))
                    )
            }
        }
        .padding(.trailing, 2)
    }
}

private struct KaonaExpandedCenterView: View {
    let state: KaonaDictationActivityAttributes.ContentState

    private var normPhase: String { KaonaWidgetPalette.normalizedPhase(state.phase) }
    private var accent: Color { KaonaWidgetPalette.accentColor(for: normPhase) }

    var body: some View {
        KaonaMiniAudioBarsView(
            barCount: 8,
            audioLevel: state.audioLevel,
            isActive: normPhase == "listening" || normPhase == "continuity",
            tint: accent,
            maxHeight: 12,
            barWidth: 2.5,
            spacing: 2.4
        )
    }
}

private struct KaonaExpandedBottomView: View {
    let state: KaonaDictationActivityAttributes.ContentState

    private var lang: KaonaUILanguage { KaonaL10n.current }
    private var normPhase: String { KaonaWidgetPalette.normalizedPhase(state.phase) }

    private var snippetLine: String {
        let trimmed = state.liveSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? KaonaWidgetStrings.fallbackPrompt(for: normPhase, lang: lang) : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snippetLine)
                .font(.system(size: 12.5, weight: state.liveSnippet.isEmpty ? .regular : .medium))
                .foregroundStyle(
                    state.liveSnippet.isEmpty
                        ? KaonaWidgetPalette.mutedText
                        : Color.white.opacity(0.95)
                )
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)

            KaonaLiveActionPillsRow(
                phase: normPhase,
                isVoiceNoteMode: state.isVoiceNoteMode,
                lang: lang,
                compact: true
            )
        }
        .padding(.top, 2)
        .environment(\.layoutDirection, lang.isRTL ? .rightToLeft : .leftToRight)
    }
}

// MARK: - 2. iOS 18+ Control Center Widgets
@available(iOS 18.0, *)
struct KaonaDictateControlWidget: ControlWidget {
    static let kind = "fr.lucasmoreau.kaonaspeech.control.dictate"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: KaonaBackgroundAudioDictationIntent()) {
                Label(KaonaWidgetStrings.controlDictateTitle(), systemImage: "waveform.circle.fill")
            }
        }
        .displayName(LocalizedStringResource(stringLiteral: KaonaWidgetStrings.controlDictateTitle()))
        .description(LocalizedStringResource(stringLiteral: KaonaWidgetStrings.controlDictateSubtitle()))
    }
}

@available(iOS 18.0, *)
struct KaonaVoiceNoteControlWidget: ControlWidget {
    static let kind = "fr.lucasmoreau.kaonaspeech.control.voicenote"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: KaonaOpenAndVoiceNoteControlIntent()) {
                Label(KaonaWidgetStrings.voiceNoteShort(), systemImage: "note.text.badge.plus")
            }
        }
        .displayName(LocalizedStringResource(stringLiteral: KaonaWidgetStrings.voiceNoteShort()))
        .description(LocalizedStringResource(stringLiteral: KaonaWidgetStrings.controlVoiceNoteSubtitle()))
    }
}

// MARK: - 3. Lock Screen & Home Screen Quick Launch Widget
struct KaonaQuickLaunchEntry: TimelineEntry {
    let date: Date
    let recordingState: String
    let isDaemonActive: Bool
    let continuityEnabled: Bool
    let latestSnippet: String
    let isFromVoiceNote: Bool
    let language: KaonaUILanguage
}

struct KaonaQuickLaunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> KaonaQuickLaunchEntry {
        buildEntry(isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (KaonaQuickLaunchEntry) -> Void) {
        completion(buildEntry(isPlaceholder: false))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<KaonaQuickLaunchEntry>) -> Void) {
        let entry = buildEntry(isPlaceholder: false)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: Date())
            ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func buildEntry(isPlaceholder: Bool) -> KaonaQuickLaunchEntry {
        let lang = KaonaL10n.current
        if isPlaceholder {
            return KaonaQuickLaunchEntry(
                date: Date(),
                recordingState: "idle",
                isDaemonActive: true,
                continuityEnabled: false,
                latestSnippet: KaonaWidgetStrings.emptyWidgetSnippet(lang),
                isFromVoiceNote: false,
                language: lang
            )
        }

        let latestNote = KaonaSharedConfig.savedNotes.first
        let latestHistory = KaonaSharedConfig.savedHistory.first

        var chosenSnippet = ""
        var fromNote = false

        if let note = latestNote, let hist = latestHistory {
            if note.timestampMs >= hist.timestampMs {
                let raw = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
                chosenSnippet = raw.isEmpty ? note.title : raw
                fromNote = true
            } else {
                chosenSnippet = hist.text.trimmingCharacters(in: .whitespacesAndNewlines)
                fromNote = false
            }
        } else if let note = latestNote {
            let raw = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
            chosenSnippet = raw.isEmpty ? note.title : raw
            fromNote = true
        } else if let hist = latestHistory {
            chosenSnippet = hist.text.trimmingCharacters(in: .whitespacesAndNewlines)
            fromNote = false
        }

        let compactSnippet = chosenSnippet
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return KaonaQuickLaunchEntry(
            date: Date(),
            recordingState: KaonaSharedConfig.recordingState,
            isDaemonActive: KaonaSharedConfig.isFlowDaemonActive,
            continuityEnabled: KaonaSharedConfig.keyboardSettings.continuityMicEnabled,
            latestSnippet: compactSnippet.isEmpty ? KaonaWidgetStrings.emptyWidgetSnippet(lang) : compactSnippet,
            isFromVoiceNote: fromNote,
            language: lang
        )
    }
}

struct KaonaQuickLaunchWidget: Widget {
    static let kind = "fr.lucasmoreau.kaonaspeech.widget.quicklaunch"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: KaonaQuickLaunchProvider()) { entry in
            KaonaQuickLaunchWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [
                            KaonaWidgetPalette.cardGradientTop,
                            KaonaWidgetPalette.cardGradientBottom
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
        }
        .configurationDisplayName(KaonaWidgetStrings.quickWidgetDisplayName())
        .description(KaonaWidgetStrings.quickWidgetDescription())
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .systemSmall])
        .contentMarginsDisabled()
    }
}

private struct KaonaQuickLaunchWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: KaonaQuickLaunchEntry

    private var statusBadgeText: String {
        if entry.recordingState == "listening" {
            return KaonaWidgetStrings.listeningBadge(entry.language)
        }
        if entry.continuityEnabled {
            return "PC"
        }
        if entry.isDaemonActive {
            return "0 ms"
        }
        return "Kaona"
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            accessoryCircularView
                .widgetURL(KaonaWidgetURLs.startFlowSession)
        case .accessoryRectangular:
            accessoryRectangularView
                .widgetURL(entry.isFromVoiceNote ? KaonaWidgetURLs.newVoiceNote : KaonaWidgetURLs.startFlowSession)
        default:
            systemSmallView
                .widgetURL(KaonaWidgetURLs.startFlowSession)
        }
    }

    // Lock Screen Circular Widget
    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            Circle()
                .strokeBorder(
                    Color.primary.opacity(entry.isDaemonActive ? 0.55 : 0.22),
                    lineWidth: 1.5
                )
                .padding(3)

            VStack(spacing: 1) {
                Image(systemName: entry.recordingState == "listening" ? "mic.fill" : "waveform")
                    .font(.system(size: 18, weight: .bold))
                    .widgetAccentable()
                if entry.isDaemonActive {
                    Text("0ms")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .opacity(0.85)
                }
            }
        }
    }

    // Lock Screen Rectangular Widget
    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: entry.isFromVoiceNote ? "note.text" : "waveform.circle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .widgetAccentable()
                Text("Kaona Flow")
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(statusBadgeText)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .opacity(0.85)
                    .lineLimit(1)
            }

            Text(entry.latestSnippet)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .environment(\.layoutDirection, entry.language.isRTL ? .rightToLeft : .leftToRight)
    }

    // Home Screen Small 2-Button Card Widget
    // Uses AppIntent Buttons (KaonaOpenAndDictateControlIntent + KaonaOpenAndVoiceNoteControlIntent)
    // because WidgetKit ignores SwiftUI Link sub-regions on .systemSmall while honoring AppIntent Buttons.
    private var systemSmallView: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Header: Kaona Orb + Title + Live Status Pill
            HStack(spacing: 6) {
                KaonaWidgetOrbView(size: 24, fallbackTint: KaonaWidgetPalette.teal)
                Text("Kaona")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)

                Spacer(minLength: 2)

                HStack(spacing: 3.5) {
                    Circle()
                        .fill(entry.isDaemonActive ? KaonaWidgetPalette.emerald : KaonaWidgetPalette.teal.opacity(0.6))
                        .frame(width: 5.5, height: 5.5)
                    Text(statusBadgeText)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(entry.isDaemonActive ? KaonaWidgetPalette.teal : KaonaWidgetPalette.mutedText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.07))
                )
            }

            // Latest Note / Dictation 1-line micro-preview
            Text(entry.latestSnippet)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(KaonaWidgetPalette.mutedText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            // Button 1: Dictate (kaonaspeech://start-flow-session / KaonaOpenAndDictateControlIntent)
            Button(intent: KaonaOpenAndDictateControlIntent()) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .font(.system(size: 12, weight: .bold))
                    Text(KaonaL10n.dictateButton(entry.language))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .opacity(0.65)
                }
                .foregroundStyle(Color.black.opacity(0.92))
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(KaonaWidgetPalette.teal)
                )
            }
            .buttonStyle(.plain)

            // Button 2: Voice Note (kaonaspeech://new-voice-note / KaonaOpenAndVoiceNoteControlIntent)
            Button(intent: KaonaOpenAndVoiceNoteControlIntent()) {
                HStack(spacing: 6) {
                    Image(systemName: "note.text.badge.plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(KaonaWidgetPalette.teal)
                    Text(KaonaWidgetStrings.voiceNoteShort(entry.language))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 33, maxHeight: 33)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(KaonaWidgetPalette.glassFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(KaonaWidgetPalette.glassStroke, lineWidth: 0.8)
                        )
                )
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .environment(\.layoutDirection, entry.language.isRTL ? .rightToLeft : .leftToRight)
    }
}
