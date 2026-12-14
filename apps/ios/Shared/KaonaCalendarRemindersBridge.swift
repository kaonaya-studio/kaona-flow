#if KAONA_MAIN_APP
import Combine
import EventKit
import Foundation
import SwiftUI
import UIKit

public struct KaonaDetectedScheduleItem: Identifiable, Equatable {
    public var id: String = UUID().uuidString
    public var title: String
    public var startDate: Date
    public var endDate: Date
    public var location: String
    public var notes: String
    public var hasExplicitDateOrTime: Bool
    public var isTaskOriented: Bool

    public init(
        title: String,
        startDate: Date,
        endDate: Date,
        location: String = "",
        notes: String = "",
        hasExplicitDateOrTime: Bool = true,
        isTaskOriented: Bool = false
    ) {
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.location = location
        self.notes = notes
        self.hasExplicitDateOrTime = hasExplicitDateOrTime
        self.isTaskOriented = isTaskOriented
    }
}

public enum KaonaSmartScheduleExtractor {
    private static let taskTriggerPattern =
        #"(?i)\b(?:rappelle(?:-moi)?|rappel|penser\s+à|pense\s+à|n['’]oublie\s+pas|il\s+faut\s+(?:que\s+je\s+)?|acheter|appeler|envoyer|payer|réserver|prendre\s+rdv|todo|to-do|remind\s+me|don['’]t\s+forget)\b"#

    private static let eventTriggerPattern =
        #"(?i)\b(?:rendez-vous|rdv|réunion|meeting|call|dentiste|médecin|docteur|déjeuner|dîner|train|vol|avion|concert|anniversaire|calendrier|agenda|google\s+calendar|demain|après-demain|apres-demain|ce\s+soir|cet\s+après-midi|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|tomorrow|tonight)\b"#

    /// Extracts an actionable schedule / task item from a dictation, voice note, meeting action item, or Camera Lens OCR text.
    /// When `alwaysFallback` is true, returns a sensible pre-filled item even if no explicit date/task keyword was detected.
    public static func extract(from rawText: String, now: Date = Date(), alwaysFallback: Bool = false) -> KaonaDetectedScheduleItem? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }

        let low = trimmed.lowercased()
        let isTask = trimmed.range(of: taskTriggerPattern, options: .regularExpression) != nil
        let hasEventCue = trimmed.range(of: eventTriggerPattern, options: .regularExpression) != nil

        var cal = Calendar.current
        cal.timeZone = .current

        var detectedStart: Date? = nil
        var detectedDurationSec: TimeInterval = 3600
        var detectedLocation: String = ""
        var matchedRangesToStrip: [Range<String.Index>] = []

        // 1. Apple NSDataDetector for dates, date ranges, and street addresses
        if let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.date.rawValue | NSTextCheckingResult.CheckingType.address.rawValue
        ) {
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let matches = detector.matches(in: trimmed, options: [], range: nsRange)
            for m in matches {
                if m.resultType == .date, let d = m.date, detectedStart == nil {
                    detectedStart = d
                    if m.duration > 300 {
                        detectedDurationSec = m.duration
                    }
                    if let swRange = Range(m.range, in: trimmed) {
                        matchedRangesToStrip.append(swRange)
                    }
                } else if m.resultType == .address, detectedLocation.isEmpty, let swRange = Range(m.range, in: trimmed) {
                    detectedLocation = String(trimmed[swRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        // 2. Rich French & English spoken relative date / weekday / hour rules
        let oralParsed = parseOralFrenchEnglishSchedule(from: low, now: now, calendar: cal)
        if let oralDate = oralParsed.start {
            // Prefer oral parser if NSDataDetector missed it OR if oral parser found an explicit French `14h30` / `dans 20 min`
            if detectedStart == nil || oralParsed.explicitClockOrOffset {
                detectedStart = oralDate
            }
            if let dur = oralParsed.durationSec {
                detectedDurationSec = dur
            }
        }

        let hasExplicitDate = (detectedStart != nil)
        guard hasExplicitDate || isTask || hasEventCue || alwaysFallback else {
            return nil
        }

        let finalStart: Date = {
            if let ds = detectedStart {
                return ds
            }
            // Default to next clean hour (+1h rounded to :00)
            let plus1h = now.addingTimeInterval(3600)
            var comps = cal.dateComponents([.year, .month, .day, .hour], from: plus1h)
            comps.minute = 0
            comps.second = 0
            return cal.date(from: comps) ?? plus1h
        }()
        let finalEnd = finalStart.addingTimeInterval(max(900, detectedDurationSec))

        let cleanTitle = buildCleanTitle(from: trimmed, strippedRanges: matchedRangesToStrip)
        return KaonaDetectedScheduleItem(
            title: cleanTitle,
            startDate: finalStart,
            endDate: finalEnd,
            location: detectedLocation,
            notes: trimmed,
            hasExplicitDateOrTime: hasExplicitDate,
            isTaskOriented: isTask && !low.contains("calendrier") && !low.contains("agenda") && !low.contains("google calendar") && !low.contains("rdv") && !low.contains("rendez-vous")
        )
    }

    private static func parseOralFrenchEnglishSchedule(
        from low: String,
        now: Date,
        calendar cal: Calendar
    ) -> (start: Date?, durationSec: TimeInterval?, explicitClockOrOffset: Bool) {
        // Relative offset: "dans 20 minutes", "dans 2 heures", "in 30 min"
        if let rxIn = try? NSRegularExpression(
            pattern: #"\b(?:dans|in)\s+(\d{1,3})\s*(min|minutes?|h|heures?|hours?)\b"#,
            options: [.caseInsensitive]
        ) {
            let nsR = NSRange(low.startIndex..<low.endIndex, in: low)
            if let m = rxIn.firstMatch(in: low, options: [], range: nsR),
               let rVal = Range(m.range(at: 1), in: low),
               let rUnit = Range(m.range(at: 2), in: low),
               let val = Double(low[rVal]), val > 0 {
                let unit = low[rUnit].lowercased()
                let secs = unit.hasPrefix("h") ? (val * 3600.0) : (val * 60.0)
                return (now.addingTimeInterval(secs), 1800, true)
            }
        }

        var dayBase: Date? = nil
        if low.contains("après-demain") || low.contains("apres-demain") || low.contains("day after tomorrow") {
            dayBase = cal.date(byAdding: .day, value: 2, to: now)
        } else if low.contains("demain") || low.contains("tomorrow") {
            dayBase = cal.date(byAdding: .day, value: 1, to: now)
        } else if low.contains("aujourd'hui") || low.contains("aujourd’hui") || low.contains("ce soir") || low.contains("cet après-midi") || low.contains("cet apres-midi") || low.contains("ce matin") || low.contains("tonight") || low.contains("today") {
            dayBase = now
        } else {
            // French & English weekdays (1 = Sunday ... 7 = Saturday in Gregorian Calendar)
            let weekdayMap: [(String, Int)] = [
                ("lundi", 2), ("monday", 2),
                ("mardi", 3), ("tuesday", 3),
                ("mercredi", 4), ("wednesday", 4),
                ("jeudi", 5), ("thursday", 5),
                ("vendredi", 6), ("friday", 6),
                ("samedi", 7), ("saturday", 7),
                ("dimanche", 1), ("sunday", 1)
            ]
            for (word, targetWd) in weekdayMap {
                if low.range(of: "\\b\(word)\\b", options: .regularExpression) != nil {
                    let currentWd = cal.component(.weekday, from: now)
                    var delta = (targetWd - currentWd + 7) % 7
                    if delta == 0 { delta = 7 }
                    dayBase = cal.date(byAdding: .day, value: delta, to: now)
                    break
                }
            }
        }

        // Time range: "de 14h à 15h30" / "from 14:00 to 15:30"
        if let rxSpan = try? NSRegularExpression(
            pattern: #"\b(?:de|from)\s+(\d{1,2})\s*(?:h|:)\s*(\d{0,2})\s*(?:à|a|to|-)\s*(\d{1,2})\s*(?:h|:)\s*(\d{0,2})\b"#,
            options: [.caseInsensitive]
        ) {
            let nsR = NSRange(low.startIndex..<low.endIndex, in: low)
            if let m = rxSpan.firstMatch(in: low, options: [], range: nsR),
               let rH1 = Range(m.range(at: 1), in: low), let h1 = Int(low[rH1]), (0...23).contains(h1),
               let rH2 = Range(m.range(at: 3), in: low), let h2 = Int(low[rH2]), (0...23).contains(h2) {
                let m1 = Range(m.range(at: 2), in: low).flatMap { Int(low[$0]) } ?? 0
                let m2 = Range(m.range(at: 4), in: low).flatMap { Int(low[$0]) } ?? 0
                let anchor = dayBase ?? now
                var comps = cal.dateComponents([.year, .month, .day], from: anchor)
                comps.hour = h1
                comps.minute = min(59, max(0, m1))
                if var startBuilt = cal.date(from: comps) {
                    if dayBase == nil && startBuilt < now {
                        startBuilt = cal.date(byAdding: .day, value: 1, to: startBuilt) ?? startBuilt
                    }
                    let minsDur = ((h2 * 60 + m2) - (h1 * 60 + m1))
                    let durSec = minsDur >= 15 ? TimeInterval(minsDur * 60) : 3600
                    return (startBuilt, durSec, true)
                }
            }
        }

        // Single explicit clock time: "à 14h30", "14h", "14:30", "midi", "minuit"
        var parsedHour: Int? = nil
        var parsedMinute: Int = 0
        var explicitClock = false

        if let rxClock = try? NSRegularExpression(
            pattern: #"\b(\d{1,2})\s*(?:h|heures?|:)\s*(\d{0,2})\b"#,
            options: [.caseInsensitive]
        ) {
            let nsR = NSRange(low.startIndex..<low.endIndex, in: low)
            if let m = rxClock.firstMatch(in: low, options: [], range: nsR),
               let rH = Range(m.range(at: 1), in: low),
               let hVal = Int(low[rH]), (0...23).contains(hVal) {
                parsedHour = hVal
                if m.numberOfRanges >= 3, let rM = Range(m.range(at: 2), in: low), let mVal = Int(low[rM]), (0...59).contains(mVal) {
                    parsedMinute = mVal
                }
                explicitClock = true
            }
        } else if low.range(of: #"\bmidi\b"#, options: .regularExpression) != nil {
            parsedHour = 12
            parsedMinute = 0
            explicitClock = true
        } else if low.contains("ce soir") || low.contains("tonight") {
            parsedHour = 19
            parsedMinute = 30
        } else if low.contains("cet après-midi") || low.contains("cet apres-midi") {
            parsedHour = 14
            parsedMinute = 30
        } else if low.contains("matin") || low.contains("morning") {
            parsedHour = 9
            parsedMinute = 0
        }

        if let h = parsedHour {
            let anchor = dayBase ?? now
            var comps = cal.dateComponents([.year, .month, .day], from: anchor)
            comps.hour = h
            comps.minute = parsedMinute
            comps.second = 0
            if var built = cal.date(from: comps) {
                if dayBase == nil && built < now.addingTimeInterval(-300) {
                    built = cal.date(byAdding: .day, value: 1, to: built) ?? built
                }
                return (built, 3600, explicitClock)
            }
        }

        if let db = dayBase {
            var comps = cal.dateComponents([.year, .month, .day], from: db)
            comps.hour = 9
            comps.minute = 0
            comps.second = 0
            return (cal.date(from: comps), 3600, false)
        }

        return (nil, nil, false)
    }

    private static func buildCleanTitle(from original: String, strippedRanges: [Range<String.Index>]) -> String {
        let firstLine = original
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? original

        var s = firstLine
        let leadPatterns = [
            #"(?i)^(?:dis\s+kaona|hey\s+kaona|ok\s+kaona)[\s,.:!\-]*"#,
            #"(?i)^(?:rappelle(?:-moi)?\s+(?:de\s+|d['’]|que\s+)?|ajoute\s+(?:un\s+)?(?:rappel|rendez-vous|rdv|événement)\s*(?:dans\s+(?:google\s+calendar|mon\s+calendrier|mon\s+agenda|rappels?))?\s*[:\-]?\s*)"#,
            #"(?i)^(?:mets\s+(?:dans\s+(?:google\s+calendar|mon\s+calendrier|mon\s+agenda|mes\s+rappels?))\s*[:\-]?\s*)"#,
            #"(?i)^(?:penser\s+à\s+|pense\s+à\s+|n['’]oublie\s+pas\s+(?:de\s+|d['’])?|il\s+faut\s+(?:que\s+je\s+)?)"#,
            #"(?i)^(?:remind\s+me\s+to\s+|add\s+(?:to\s+(?:google\s+)?calendar|a\s+reminder)\s*[:\-]?\s*)"#
        ]
        for pat in leadPatterns {
            s = s.replacingOccurrences(of: pat, with: "", options: .regularExpression)
        }

        let trailTimePatterns = [
            #"(?i)\s+(?:dans\s+(?:google\s+calendar|google\s+agenda|mon\s+calendrier|mon\s+agenda|rappels?))\b.*$"#,
            #"(?i)\s+(?:après-demain|apres-demain|demain|aujourd['’]hui|ce\s+soir|cet\s+après-midi|ce\s+matin|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)(?:\s+prochain)?(?:\s+(?:matin|midi|soir|après-midi))?(?:\s+à\s+\d{1,2}\s*(?:h|heures?|:)\s*\d{0,2})?\s*[.!?]*$"#,
            #"(?i)\s+à\s+\d{1,2}\s*(?:h|heures?|:)\s*\d{0,2}\s*[.!?]*$"#,
            #"(?i)\s+dans\s+\d{1,3}\s*(?:min|minutes?|h|heures?)\s*[.!?]*$"#
        ]
        for pat in trailTimePatterns {
            let candidate = s.replacingOccurrences(of: pat, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-"))
            if candidate.count >= 3 {
                s = candidate
            }
        }

        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-•*"))
        if s.isEmpty {
            s = String(firstLine.prefix(72)).trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-"))
        }
        if let f = s.first, f.isLowercase {
            s = f.uppercased() + s.dropFirst()
        }
        if s.count > 85 {
            s = String(s.prefix(82)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return s
    }
}

@MainActor
public final class KaonaCalendarRemindersBridge: ObservableObject {
    public static let shared = KaonaCalendarRemindersBridge()

    @Published public var lastFeedbackBanner: String = ""
    @Published public var lastFeedbackSucceeded: Bool = true

    private let eventStore = EKEventStore()
    private var clearBannerTask: Task<Void, Never>?

    private init() {}

    public func showTemporaryBanner(_ text: String, ok: Bool = true) {
        lastFeedbackBanner = text
        lastFeedbackSucceeded = ok
        clearBannerTask?.cancel()
        clearBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.lastFeedbackBanner = ""
        }
    }

    // MARK: - 1. Native iOS Reminders (`EKReminder`)
    public func addAppleReminder(
        item: KaonaDetectedScheduleItem,
        lang: KaonaUILanguage = KaonaL10n.current
    ) async -> (ok: Bool, message: String) {
        let granted: Bool
        do {
            if #available(iOS 17.0, *) {
                granted = try await eventStore.requestFullAccessToReminders()
            } else {
                granted = try await eventStore.requestAccess(to: .reminder)
            }
        } catch {
            granted = false
        }

        guard granted else {
            let msg = lang == .fr
                ? "Autorise « Rappels » dans Réglages iOS → Kaona Flow."
                : "Please allow Reminders access in iOS Settings → Kaona Flow."
            showTemporaryBanner(msg, ok: false)
            return (false, msg)
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.title = item.title
        if !item.notes.isEmpty && item.notes != item.title {
            reminder.notes = item.notes
        }
        reminder.calendar = eventStore.defaultCalendarForNewReminders() ?? eventStore.calendars(for: .reminder).first

        if item.hasExplicitDateOrTime {
            var cal = Calendar.current
            cal.timeZone = .current
            reminder.dueDateComponents = cal.dateComponents([.year, .month, .day, .hour, .minute], from: item.startDate)
            reminder.addAlarm(EKAlarm(absoluteDate: item.startDate))
        }

        do {
            try eventStore.save(reminder, commit: true)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let msg = lang == .fr
                ? "☑️ Ajouté dans Rappels iOS : « \(item.title) »"
                : "☑️ Added to iOS Reminders: “\(item.title)”"
            showTemporaryBanner(msg, ok: true)
            return (true, msg)
        } catch {
            let msg = error.localizedDescription
            showTemporaryBanner(msg, ok: false)
            return (false, msg)
        }
    }

    // MARK: - 2. Native Apple Calendar (`EKEvent`)
    public func addAppleCalendarEvent(
        item: KaonaDetectedScheduleItem,
        lang: KaonaUILanguage = KaonaL10n.current
    ) async -> (ok: Bool, message: String) {
        let granted: Bool
        do {
            if #available(iOS 17.0, *) {
                granted = try await eventStore.requestWriteOnlyAccessToEvents()
            } else {
                granted = try await eventStore.requestAccess(to: .event)
            }
        } catch {
            granted = false
        }

        guard granted else {
            let msg = lang == .fr
                ? "Autorise « Calendrier » dans Réglages iOS → Kaona Flow."
                : "Please allow Calendar access in iOS Settings → Kaona Flow."
            showTemporaryBanner(msg, ok: false)
            return (false, msg)
        }

        let event = EKEvent(eventStore: eventStore)
        event.title = item.title
        event.startDate = item.startDate
        event.endDate = max(item.endDate, item.startDate.addingTimeInterval(900))
        if !item.location.isEmpty {
            event.location = item.location
        }
        if !item.notes.isEmpty && item.notes != item.title {
            event.notes = item.notes
        }
        event.calendar = eventStore.defaultCalendarForNewEvents ?? eventStore.calendars(for: .event).first
        event.addAlarm(EKAlarm(relativeOffset: -900))

        do {
            try eventStore.save(event, span: .thisEvent)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let df = DateFormatter()
            df.locale = Locale(identifier: lang == .fr ? "fr_FR" : "en_US")
            df.dateStyle = .short
            df.timeStyle = .short
            let stamp = df.string(from: item.startDate)
            let msg = lang == .fr
                ? "📆 Ajouté au Calendrier iOS : « \(item.title) » (\(stamp))"
                : "📆 Added to iOS Calendar: “\(item.title)” (\(stamp))"
            showTemporaryBanner(msg, ok: true)
            return (true, msg)
        } catch {
            let msg = error.localizedDescription
            showTemporaryBanner(msg, ok: false)
            return (false, msg)
        }
    }

    // MARK: - 3. Google Calendar Universal Link Bridge (Opens Google Calendar iOS App or Web)
    public static func buildGoogleCalendarTemplateURL(for item: KaonaDetectedScheduleItem) -> URL? {
        let utcFmt = DateFormatter()
        utcFmt.locale = Locale(identifier: "en_US_POSIX")
        utcFmt.timeZone = TimeZone(secondsFromGMT: 0)
        utcFmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"

        let safeEnd = max(item.endDate, item.startDate.addingTimeInterval(1800))
        let datesParam = "\(utcFmt.string(from: item.startDate))/\(utcFmt.string(from: safeEnd))"

        var comps = URLComponents(string: "https://calendar.google.com/calendar/render")
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "action", value: "TEMPLATE"),
            URLQueryItem(name: "text", value: item.title),
            URLQueryItem(name: "dates", value: datesParam)
        ]
        if !item.notes.isEmpty {
            queryItems.append(URLQueryItem(name: "details", value: String(item.notes.prefix(1200))))
        }
        if !item.location.isEmpty {
            queryItems.append(URLQueryItem(name: "location", value: item.location))
        }
        comps?.queryItems = queryItems
        return comps?.url
    }

    public func openInGoogleCalendar(
        item: KaonaDetectedScheduleItem,
        lang: KaonaUILanguage = KaonaL10n.current
    ) -> (ok: Bool, message: String) {
        guard let url = Self.buildGoogleCalendarTemplateURL(for: item) else {
            return (false, "Invalid Google Calendar URL")
        }
        // Strict no-network mode: the link carries the event's title, notes and place to Google.
        guard KaonaNetworkGate.permits(url) else {
            let msg = KaonaL10n.tr("strict.blocked", lang)
            showTemporaryBanner(msg, ok: false)
            return (false, msg)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        let msg = lang == .fr
            ? "📅 Ouvert dans Google Calendar : « \(item.title) »"
            : "📅 Opened in Google Calendar: “\(item.title)”"
        showTemporaryBanner(msg, ok: true)
        return (true, msg)
    }
}

// MARK: - Reusable 1-Tap Native Bridge Bar (`☑️ Rappel iOS` · `📆 Calendrier` · `📅 Google Calendar`)
public struct KaonaQuickScheduleStripView: View {
    public let sourceText: String
    public let lang: KaonaUILanguage
    public var alwaysShowCompactTrigger: Bool = false

    @State private var localToast: String = ""
    @State private var localToastOk: Bool = true
    @State private var editingItem: KaonaDetectedScheduleItem? = nil

    public init(sourceText: String, lang: KaonaUILanguage, alwaysShowCompactTrigger: Bool = false) {
        self.sourceText = sourceText
        self.lang = lang
        self.alwaysShowCompactTrigger = alwaysShowCompactTrigger
    }

    private var detectedItem: KaonaDetectedScheduleItem? {
        KaonaSmartScheduleExtractor.extract(from: sourceText, alwaysFallback: alwaysShowCompactTrigger)
    }

    private func formattedStart(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: lang == .fr ? "fr_FR" : "en_US")
        df.doesRelativeDateFormatting = true
        df.dateStyle = .short
        df.timeStyle = .short
        return df.string(from: date)
    }

    private func showLocalResult(_ res: (ok: Bool, message: String)) {
        localToast = res.message
        localToastOk = res.ok
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            if localToast == res.message {
                localToast = ""
            }
        }
    }

    public var body: some View {
        if let item = detectedItem {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: item.isTaskOriented ? "checklist.checked" : "calendar.badge.clock")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    Text(
                        item.hasExplicitDateOrTime
                            ? "\(formattedStart(item.startDate)) · « \(item.title) »"
                            : "« \(item.title) »"
                    )
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(white: 0.88))
                    .lineLimit(1)

                    Spacer(minLength: 4)

                    Button(action: {
                        editingItem = item
                    }) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(white: 0.72))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button(action: {
                            Task {
                                let res = await KaonaCalendarRemindersBridge.shared.addAppleReminder(item: item, lang: lang)
                                showLocalResult(res)
                            }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "checklist")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(lang == .fr ? "Rappel iOS" : "iOS Reminder")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    item.isTaskOriented
                                        ? Color(red: 0.22, green: 0.56, blue: 0.52)
                                        : Color.white.opacity(0.11)
                                )
                            )
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            Task {
                                let res = await KaonaCalendarRemindersBridge.shared.addAppleCalendarEvent(item: item, lang: lang)
                                showLocalResult(res)
                            }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "calendar.badge.plus")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(lang == .fr ? "Calendrier iOS" : "iOS Calendar")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    !item.isTaskOriented
                                        ? Color(red: 0.34, green: 0.44, blue: 0.88)
                                        : Color.white.opacity(0.11)
                                )
                            )
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            let res = KaonaCalendarRemindersBridge.shared.openInGoogleCalendar(item: item, lang: lang)
                            showLocalResult(res)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "globe.europe.africa.fill")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text("Google Calendar")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(red: 0.16, green: 0.50, blue: 0.86).opacity(0.88)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !localToast.isEmpty {
                    Text(localToast)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(localToastOk ? Color(red: 0.52, green: 0.94, blue: 0.76) : .orange)
                        .lineLimit(2)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.055))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.22), lineWidth: 1)
                    )
            )
            .sheet(item: $editingItem) { editable in
                KaonaScheduleEditSheetView(initialItem: editable, lang: lang) { result in
                    showLocalResult(result)
                }
            }
        }
    }
}

private struct KaonaScheduleEditSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var startDate: Date
    @State private var durationMinutes: Int
    @State private var location: String
    @State private var notes: String

    let lang: KaonaUILanguage
    let hasExplicitInitialDate: Bool
    let onActionFinished: ((ok: Bool, message: String)) -> Void

    init(
        initialItem: KaonaDetectedScheduleItem,
        lang: KaonaUILanguage,
        onActionFinished: @escaping ((ok: Bool, message: String)) -> Void
    ) {
        _title = State(initialValue: initialItem.title)
        _startDate = State(initialValue: initialItem.startDate)
        let mins = max(15, Int(initialItem.endDate.timeIntervalSince(initialItem.startDate) / 60.0))
        _durationMinutes = State(initialValue: [15, 30, 45, 60, 90, 120].contains(mins) ? mins : 60)
        _location = State(initialValue: initialItem.location)
        _notes = State(initialValue: initialItem.notes)
        self.lang = lang
        self.hasExplicitInitialDate = initialItem.hasExplicitDateOrTime
        self.onActionFinished = onActionFinished
    }

    private var currentBuiltItem: KaonaDetectedScheduleItem {
        KaonaDetectedScheduleItem(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Rendez-vous" : title.trimmingCharacters(in: .whitespacesAndNewlines),
            startDate: startDate,
            endDate: startDate.addingTimeInterval(TimeInterval(durationMinutes * 60)),
            location: location.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            hasExplicitDateOrTime: true,
            isTaskOriented: false
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(lang == .fr ? "Titre & Lieu" : "Title & Location") {
                    TextField(lang == .fr ? "Titre" : "Title", text: $title)
                    TextField(lang == .fr ? "Lieu (optionnel)" : "Location (optional)", text: $location)
                }

                Section(lang == .fr ? "Date & Durée" : "Date & Duration") {
                    DatePicker(
                        lang == .fr ? "Début" : "Starts",
                        selection: $startDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    Picker(lang == .fr ? "Durée" : "Duration", selection: $durationMinutes) {
                        Text("15 min").tag(15)
                        Text("30 min").tag(30)
                        Text("45 min").tag(45)
                        Text("1 h").tag(60)
                        Text("1 h 30").tag(90)
                        Text("2 h").tag(120)
                    }
                }

                Section(lang == .fr ? "Notes" : "Notes") {
                    TextEditor(text: $notes)
                        .frame(minHeight: 72)
                }

                Section(lang == .fr ? "Envoyer vers…" : "Send to…") {
                    Button(action: {
                        let item = currentBuiltItem
                        Task {
                            let res = await KaonaCalendarRemindersBridge.shared.addAppleReminder(item: item, lang: lang)
                            onActionFinished(res)
                            dismiss()
                        }
                    }) {
                        Label(lang == .fr ? "Ajouter dans Rappels iOS" : "Add to iOS Reminders", systemImage: "checklist")
                    }

                    Button(action: {
                        let item = currentBuiltItem
                        Task {
                            let res = await KaonaCalendarRemindersBridge.shared.addAppleCalendarEvent(item: item, lang: lang)
                            onActionFinished(res)
                            dismiss()
                        }
                    }) {
                        Label(lang == .fr ? "Ajouter dans Calendrier iOS" : "Add to iOS Calendar", systemImage: "calendar.badge.plus")
                    }

                    Button(action: {
                        let item = currentBuiltItem
                        let res = KaonaCalendarRemindersBridge.shared.openInGoogleCalendar(item: item, lang: lang)
                        onActionFinished(res)
                        dismiss()
                    }) {
                        Label(lang == .fr ? "Ouvrir dans Google Calendar" : "Open in Google Calendar", systemImage: "globe.europe.africa.fill")
                    }
                }
            }
            .navigationTitle(lang == .fr ? "Planifier / Rappel" : "Schedule / Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(lang == .fr ? "Fermer" : "Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
