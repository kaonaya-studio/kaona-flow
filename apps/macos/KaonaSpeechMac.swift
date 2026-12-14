import Cocoa
import AVFoundation
import ApplicationServices

// ============================================================================
// Kaona Speech for macOS — Native Menu Bar + Non-Activating Floating Pill
// Transcription on the Mac itself (LocalTranscriber.swift); optional polish by the PC engine.
// ============================================================================

struct MobileTranscribeResponse: Codable {
    let ok: Bool
    let raw_text: String?
    let polished_text: String?
    let final_text: String?
    let latency_ms: Int?
    let llm_provider: String?
    let error: String?
}

final class KaonaFloatingPillView: NSView {
    var isRecording: Bool = false { didSet { needsDisplay = true } }
    var isProcessing: Bool = false { didSet { needsDisplay = true } }
    var bars: [CGFloat] = Array(repeating: 0.15, count: 16) { didSet { needsDisplay = true } }
    var statusText: String = "" { didSet { needsDisplay = true } }
    var orbImage: NSImage?

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isRecording || isProcessing else { return }

        let pillRect = bounds.insetBy(dx: 4, dy: 4)
        let path = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2)

        // Deep charcoal obsidian background
        NSColor(calibratedRed: 0.055, green: 0.055, blue: 0.068, alpha: 0.96).setFill()
        path.fill()

        // Subtle glowing border
        let borderColor = isRecording
            ? NSColor(calibratedRed: 0.408, green: 0.741, blue: 0.690, alpha: 0.55)
            : NSColor(calibratedRed: 0.937, green: 0.937, blue: 0.788, alpha: 0.45)
        borderColor.setStroke()
        path.lineWidth = 1.2
        path.stroke()

        // Draw Orb Soft on the left
        let orbSize: CGFloat = 24
        let orbRect = NSRect(x: pillRect.minX + 12, y: pillRect.midY - orbSize / 2, width: orbSize, height: orbSize)
        if let img = orbImage {
            img.draw(in: orbRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        } else {
            let orbPath = NSBezierPath(ovalIn: orbRect)
            NSColor.white.withAlphaComponent(0.9).setFill()
            orbPath.fill()
        }

        if isRecording {
            // Draw 16-bar symmetric Audio Spectrum
            let barCount = bars.count
            let barWidth: CGFloat = 3.0
            let barGap: CGFloat = 3.2
            let totalWidth = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barGap
            let startX = pillRect.midX - totalWidth / 2 + 12
            let maxBarHeight: CGFloat = 24.0

            for i in 0..<barCount {
                let level = max(0.15, min(1.0, bars[i]))
                let h = max(4.0, level * maxBarHeight)
                let bx = startX + CGFloat(i) * (barWidth + barGap)
                let by = pillRect.midY - h / 2
                let bRect = NSRect(x: bx, y: by, width: barWidth, height: h)
                let bPath = NSBezierPath(roundedRect: bRect, xRadius: 1.5, yRadius: 1.5)
                NSColor.white.withAlphaComponent(0.65 + 0.35 * level).setFill()
                bPath.fill()
            }
        } else if isProcessing {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor(calibratedRed: 0.937, green: 0.937, blue: 0.788, alpha: 1.0)
            ]
            let str = NSAttributedString(string: statusText.isEmpty ? "Polissage IA…" : statusText, attributes: attrs)
            let size = str.size()
            str.draw(at: NSPoint(x: pillRect.midX - size.width / 2 + 10, y: pillRect.midY - size.height / 2))
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var pillPanel: NSPanel!
    private var pillView: KaonaFloatingPillView!
    private var settingsWindow: NSWindow?

    private var audioRecorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var isRecording = false
    private var isProcessing = false
    private var agcPeak: Float = 0.015

    private var serverURL: String {
        get { UserDefaults.standard.string(forKey: "kaona_server_url") ?? "http://localhost:18765" }
        set { UserDefaults.standard.set(newValue, forKey: "kaona_server_url") }
    }

    private var languageID: String {
        get { UserDefaults.standard.string(forKey: "kaona_language") ?? "fr-FR" }
        set { UserDefaults.standard.set(newValue, forKey: "kaona_language") }
    }

    /// Off by default: the PC engine is only asked to polish when the user turns it on.
    private var polishWithPC: Bool {
        get { UserDefaults.standard.bool(forKey: "kaona_polish_pc") }
        set { UserDefaults.standard.set(newValue, forKey: "kaona_polish_pc") }
    }

    private lazy var transcriber = LocalTranscriber(localeIdentifier: languageID)
    private var languageItems: [NSMenuItem] = []
    private var polishItem: NSMenuItem?

    private var tempAudioURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kaona_mac_dictation.wav")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMenuBar()
        setupFloatingPill()
        setupGlobalHotkey()
        let t = transcriber
        Task.detached { await t.prepare() }
        // A menu-bar app shows nothing when opened: show a window, so opening it from
        // the Finder or Spotlight visibly does something (and the icon may hide behind the notch).
        showHomeWindow()
    }

    // Opening the app again (Finder, Spotlight, Dock) brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showHomeWindow()
        return true
    }

    private var homeWindow: NSWindow?
    private var accessLabel: NSTextField?
    private var micLabel: NSTextField?
    private var languagePopup: NSPopUpButton?
    private var polishCheckbox: NSButton?

    @objc private func showHomeWindow() {
        if homeWindow == nil { homeWindow = makeHomeWindow() }
        refreshHomeWindow()
        NSApp.activate(ignoringOtherApps: true)
        homeWindow?.makeKeyAndOrderFront(nil)
    }

    private func makeHomeWindow() -> NSWindow {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 400),
                           styleMask: [.titled, .closable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = "Kaona Speech"
        win.isReleasedWhenClosed = false
        win.delegate = self

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView()
        header.spacing = 12
        if let orb = loadOrbImage() {
            let iv = NSImageView(image: orb)
            iv.widthAnchor.constraint(equalToConstant: 48).isActive = true
            iv.heightAnchor.constraint(equalToConstant: 48).isActive = true
            header.addArrangedSubview(iv)
        }
        let title = NSTextField(labelWithString: "Kaona Speech")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        header.addArrangedSubview(title)
        stack.addArrangedSubview(header)

        let how = NSTextField(wrappingLabelWithString:
            "Maintiens la touche Option de droite (ou Option + Espace) pour dicter. Le texte est transcrit sur ce Mac puis collé dans l'app au premier plan. Kaona Speech reste dans la barre des menus.")
        how.preferredMaxLayoutWidth = 390
        stack.addArrangedSubview(how)

        let access = NSTextField(labelWithString: "")
        let accessButton = NSButton(title: "Autoriser…", target: self, action: #selector(askAccessibility))
        stack.addArrangedSubview(row(access, accessButton))
        accessLabel = access

        let mic = NSTextField(labelWithString: "")
        let micButton = NSButton(title: "Autoriser…", target: self, action: #selector(askMicrophone))
        stack.addArrangedSubview(row(mic, micButton))
        micLabel = mic

        let popup = NSPopUpButton()
        for (id, name) in [("fr-FR", "Français"), ("en-US", "English")] {
            popup.addItem(withTitle: name)
            popup.lastItem?.representedObject = id
        }
        popup.target = self
        popup.action = #selector(languageFromPopup(_:))
        stack.addArrangedSubview(row(NSTextField(labelWithString: "Langue de dictée"), popup))
        languagePopup = popup

        let polish = NSButton(checkboxWithTitle: "Polir le texte avec le PC (s'il est allumé)", target: self, action: #selector(togglePolish))
        stack.addArrangedSubview(polish)
        polishCheckbox = polish

        let buttons = NSStackView()
        buttons.spacing = 10
        buttons.addArrangedSubview(NSButton(title: "Essayer la dictée", target: self, action: #selector(toggleDictationFromMenu)))
        buttons.addArrangedSubview(NSButton(title: "Quitter Kaona Speech", target: self, action: #selector(quitApp)))
        stack.addArrangedSubview(buttons)

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])
        win.contentView = content
        win.center()
        return win
    }

    private func row(_ left: NSView, _ right: NSView) -> NSStackView {
        let r = NSStackView(views: [left, right])
        r.spacing = 10
        return r
    }

    func refreshHomeWindowFromDelegate() { refreshHomeWindow() }

    private func refreshHomeWindow() {
        let trusted = AXIsProcessTrusted()
        accessLabel?.stringValue = trusted
            ? "✓ Accessibilité autorisée (raccourci et collage)"
            : "✗ Accessibilité à autoriser (raccourci et collage)"
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        micLabel?.stringValue = mic == .authorized ? "✓ Micro autorisé" : "✗ Micro à autoriser"
        if let popup = languagePopup,
           let item = popup.itemArray.first(where: { ($0.representedObject as? String) == languageID }) {
            popup.select(item)
        }
        polishCheckbox?.state = polishWithPC ? .on : .off
    }

    @objc private func askAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func askMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { self.refreshHomeWindow() }
            }
        default:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    @objc private func languageFromPopup(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        setLanguage(id)
    }

    private func loadOrbImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "orb-soft", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSImage(named: NSImage.Name("AppIcon"))
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let img = loadOrbImage() {
                let resized = NSImage(size: NSSize(width: 18, height: 18))
                resized.lockFocus()
                img.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
                resized.unlockFocus()
                button.image = resized
            } else {
                button.title = "◉ Kaona"
            }
            button.toolTip = "Kaona Speech — Maintenir Option Droite (ou Option+Espace) pour dicter"
        }

        let menu = NSMenu()
        let titleItem = NSMenuItem(title: "Kaona Speech (macOS)", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.addItem(NSMenuItem(title: "Ouvrir la fenêtre Kaona Speech…", action: #selector(showHomeWindow), keyEquivalent: "o"))
        menu.addItem(NSMenuItem.separator())

        let toggleItem = NSMenuItem(title: "Démarrer / Arrêter la dictée (Option Droite)", action: #selector(toggleDictationFromMenu), keyEquivalent: " ")
        toggleItem.keyEquivalentModifierMask = [.option]
        menu.addItem(toggleItem)

        menu.addItem(NSMenuItem.separator())
        for (id, name) in [("fr-FR", "Français"), ("en-US", "English")] {
            let item = NSMenuItem(title: "Langue : \(name)", action: #selector(pickLanguage(_:)), keyEquivalent: "")
            item.representedObject = id
            item.state = id == languageID ? .on : .off
            languageItems.append(item)
            menu.addItem(item)
        }

        menu.addItem(NSMenuItem.separator())
        let polish = NSMenuItem(title: "Polir le texte avec le PC (si allumé)", action: #selector(togglePolish), keyEquivalent: "")
        polish.state = polishWithPC ? .on : .off
        polishItem = polish
        menu.addItem(polish)
        let configItem = NSMenuItem(title: "Adresse du PC Kaona…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        menu.addItem(configItem)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quitter Kaona Speech", action: #selector(quitApp), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func setupFloatingPill() {
        let width: CGFloat = 178
        let height: CGFloat = 44
        let screenRect = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelRect = NSRect(
            x: screenRect.midX - width / 2,
            y: screenRect.minY + 18,
            width: width,
            height: height
        )

        pillPanel = NSPanel(
            contentRect: panelRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pillPanel.level = .floating
        pillPanel.backgroundColor = .clear
        pillPanel.isOpaque = false
        pillPanel.hasShadow = true
        pillPanel.ignoresMouseEvents = true
        pillPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        pillView = KaonaFloatingPillView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        pillView.orbImage = loadOrbImage()
        pillPanel.contentView = pillView
        pillPanel.orderOut(nil) // Auto-hidden when idle (OLED burn-in protection)
    }

    private func setupGlobalHotkey() {
        // Right Option (keyCode 61) hold-to-talk OR Option+Space toggle
        NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self = self else { return }
            if event.type == .flagsChanged && event.keyCode == 61 {
                let optionPressed = event.modifierFlags.contains(.option)
                DispatchQueue.main.async {
                    if optionPressed && !self.isRecording && !self.isProcessing {
                        self.startDictation()
                    } else if !optionPressed && self.isRecording {
                        self.stopDictation()
                    }
                }
            } else if event.type == .keyDown && event.keyCode == 49 && event.modifierFlags.contains(.option) {
                DispatchQueue.main.async {
                    self.toggleDictationFromMenu()
                }
            }
        }
    }

    @objc private func toggleDictationFromMenu() {
        if isRecording {
            stopDictation()
        } else if !isProcessing {
            startDictation()
        }
    }

    private func startDictation() {
        guard !isRecording else { return }
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        do {
            try? FileManager.default.removeItem(at: tempAudioURL)
            let rec = try AVAudioRecorder(url: tempAudioURL, settings: settings)
            rec.isMeteringEnabled = true
            rec.prepareToRecord()
            rec.record()
            self.audioRecorder = rec
            self.isRecording = true

            pillView.isRecording = true
            pillView.isProcessing = false
            pillPanel.orderFrontRegardless()

            meterTimer?.invalidate()
            meterTimer = Timer.scheduledTimer(withTimeInterval: 0.045, repeats: true) { [weak self] _ in
                self?.updateMeters()
            }
        } catch {
            NSSound.beep()
        }
    }

    private func updateMeters() {
        guard let rec = audioRecorder, isRecording else { return }
        rec.updateMeters()
        let power = rec.averagePower(forChannel: 0) // -160 .. 0 dB
        let linear = powf(10.0, power / 20.0)
        if linear > agcPeak {
            agcPeak = agcPeak * 0.65 + linear * 0.35
        } else {
            agcPeak = max(0.008, agcPeak * 0.992)
        }
        let norm = CGFloat(min(1.0, max(0.0, (linear / max(agcPeak, 0.008)) * 1.15)))
        let weights: [CGFloat] = [0.32, 0.46, 0.62, 0.78, 0.90, 0.98, 1.0, 0.95, 0.95, 1.0, 0.98, 0.90, 0.78, 0.62, 0.46, 0.32]
        var nextBars: [CGFloat] = []
        for i in 0..<16 {
            let jitter = CGFloat.random(in: 0.86...1.14)
            let v = norm > 0.08 ? min(1.0, max(0.18, norm * weights[i] * jitter)) : 0.14
            nextBars.append(v)
        }
        pillView.bars = nextBars
    }

    private func stopDictation() {
        guard isRecording else { return }
        meterTimer?.invalidate()
        meterTimer = nil
        audioRecorder?.stop()
        audioRecorder = nil
        isRecording = false
        isProcessing = true

        pillView.isRecording = false
        pillView.isProcessing = true
        pillView.statusText = "Transcription…"

        let fileURL = tempAudioURL
        guard let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size]) as? Int, size > 1024 else {
            finishAndHidePill()
            return
        }

        let t = transcriber
        let polish = polishWithPC
        Task { [weak self] in
            var text = ""
            do {
                text = tidyTranscript(try await t.transcribe(fileURL: fileURL))
            } catch {
                NSLog("[kaona-speech] transcription failed: \(error.localizedDescription)")
            }
            if polish, !text.isEmpty, let polished = await self?.polishOnPC(fileURL: fileURL) {
                text = polished
            }
            let finalText = text
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.finishAndHidePill()
                if finalText.isEmpty { NSSound.beep() } else { self.injectTextIntoActiveApp(finalText) }
            }
        }
    }

    /// Sends the recording to the PC engine for its Whisper + LLM polish; nil if it does not answer quickly.
    private func polishOnPC(fileURL: URL) async -> String? {
        guard let wavData = try? Data(contentsOf: fileURL),
              let url = URL(string: "\(serverURL)/api/mobile/transcribe") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        let frontApp = await MainActor.run { NSWorkspace.shared.frontmostApplication?.localizedName ?? "macOS" }
        let payload: [String: Any] = [
            "audio_wav_base64": wavData.base64EncodedString(),
            "app_name": frontApp,
            "device_name": Host.current().localizedName ?? "Mac",
            "language": "fr+en"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let decoded = try? JSONDecoder().decode(MobileTranscribeResponse.self, from: data),
              let text = decoded.polished_text ?? decoded.final_text,
              !text.isEmpty else { return nil }
        return text
    }

    @objc private func pickLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setLanguage(id)
    }

    private func setLanguage(_ id: String) {
        languageID = id
        transcriber.localeIdentifier = id
        for item in languageItems { item.state = (item.representedObject as? String) == id ? .on : .off }
        refreshHomeWindow()
        let t = transcriber
        Task.detached { await t.prepare() }
    }

    @objc private func togglePolish() {
        polishWithPC.toggle()
        polishItem?.state = polishWithPC ? .on : .off
        refreshHomeWindow()
    }

    private func finishAndHidePill() {
        isProcessing = false
        pillView.isRecording = false
        pillView.isProcessing = false
        pillPanel.orderOut(nil)
    }

    private func injectTextIntoActiveApp(_ text: String) {
        let pb = NSPasteboard.general
        let oldString = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)

        // Simulate Cmd+V via CGEvent
        let src = CGEventSource(stateID: .hidSystemState)
        let vKeyCode: CGKeyCode = 9 // 'v' on macOS virtual keycodes
        if let down = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: false) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }

        // Restore previous clipboard after 450 ms
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if let old = oldString {
                pb.clearContents()
                pb.setString(old, forType: .string)
            }
        }
    }

    @objc private func openSettingsWindow() {
        let alert = NSAlert()
        alert.messageText = "Kaona Speech — Serveur Moteur IA"
        alert.informativeText = "URL du serveur Kaona Speech (PC sur LAN ou Tailscale) :"
        alert.addButton(withTitle: "Enregistrer")
        alert.addButton(withTitle: "Annuler")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        input.stringValue = serverURL
        alert.accessoryView = input
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let trimmed = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                serverURL = trimmed
            }
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// Refresh the permission lines when coming back from System Settings.
extension AppDelegate: NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) {
        refreshHomeWindowFromDelegate()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
