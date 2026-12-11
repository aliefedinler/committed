// Committed: deep-work watcher. Open it like any app (Applications, Spotlight,
// Dock); the window has the big on/off switch. It also lives in the menu bar,
// and ⌃⌥⌘F toggles a session from anywhere. While on, the camera watches for
// phone use, looking away and posture.
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ServiceManagement
import SwiftUI
import UserNotifications

let appName = "Committed"
let home = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".committed")

enum Store {
    static func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
        (try? Data(contentsOf: home.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    static func save<T: Encodable>(_ value: T, _ name: String) {
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(value).write(to: home.appendingPathComponent(name))
    }
    /// Settings from config.json laid over the defaults, so a config written by an
    /// older version (missing newer keys) keeps your edits instead of resetting.
    static func loadSettings() -> Settings {
        let defaults = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings()))) as? [String: Any] ?? [:]
        let mine = (try? Data(contentsOf: home.appendingPathComponent("config.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let merged = defaults.merging(mine) { _, user in user }
        return (try? JSONSerialization.data(withJSONObject: merged))
            .flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }
    static func append(_ line: String, _ name: String, maxBytes: Int = 2_000_000) {
        let url = home.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > maxBytes {
            try? FileManager.default.removeItem(at: url.appendingPathExtension("old"))
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("old"))
        }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var item: NSStatusItem!
    private var window: NSWindow?
    private let model = Model()
    private let watcher = Watcher()
    private var engine: Engine!
    private var sessionStart: Date?
    private var ticker: Timer?
    private var lastLog = 0.0
    private var cameraError: String?
    private var hotKey: EventHotKeyRef?
    private let overlay = Overlay()
    private let snow = Snow()
    /// Paused: camera off, nothing counts, no alerts. `pauseUntil` nil = until you resume.
    private var pausedAt: Date?
    private var pauseUntil: Date?
    var paused: Bool { pausedAt != nil }
    /// Calibration waits for the first frame with a face (camera warm-up, permission prompt).
    private var pendingCalibration: CalibrationStep?
    /// The steps still to run this calibration, each with the screen its card shows on.
    private var calibrationQueue: [(step: CalibrationStep, screen: NSScreen?)] = []
    // Plan, day totals, drift.
    private var settings = Settings()
    private var tasks: [TodoTask] = []
    private var chosenTask: UUID?
    private var day = DayLog(day: DayLog.key())
    private var drift: Drift!
    private var lastStats = Stats()
    private var lastTick = Date()
    private var lastPace = Date()
    private var lastSave = Date()
    private var overNudged: Set<UUID> = []
    private var driftCardIsApp = false
    private var planTimer: Timer?

    var running: Bool { sessionStart != nil }

    func applicationDidFinishLaunching(_ n: Notification) {
        settings = Store.loadSettings()
        Store.save(settings, "config.json")
        drift = Drift(distracting: settings.distractingApps + settings.distractingSites, driftAfter: settings.driftAfter, hopLimit: settings.hopLimit)
        let weekAgo = Date().addingTimeInterval(-7 * 86400)
        tasks = (Store.load("tasks.json", as: [TodoTask].self) ?? []).filter { !$0.done || ($0.doneAt ?? .distantPast) > weekAgo }
        if let d = Store.load("today.json", as: DayLog.self), d.day == DayLog.key() { day = d }
        verdicts = Store.load("verdicts.json", as: Verdicts.self) ?? Verdicts()
        frontApp = NSWorkspace.shared.frontmostApplication?.localizedName
        model.notionConnected = Store.load("notion.json", as: NotionConfig.self) != nil
        planTimer = Timer.scheduledTimer(timeInterval: 30, target: self, selector: #selector(planTick), userInfo: nil, repeats: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.planTick() }
        engine = Engine(settings: settings, baseline: Store.load("calibration.json", as: Baseline.self))
        engine.phonePoses = Store.load("phone-poses.json", as: [PhonePose].self) ?? []

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        let menu = NSMenu(); menu.delegate = self; item.menu = menu

        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        watcher.onFrame = { [weak self] f in DispatchQueue.main.async { self?.handle(f) } }
        watcher.onError = { [weak self] msg in DispatchQueue.main.async { self?.cameraFailed(msg) } }

        registerHotKey()
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screenSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screenWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(screenSlept), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        ws.addObserver(self, selector: #selector(screenWoke), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        ws.addObserver(self, selector: #selector(appActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        model.showGuide = Store.load("guide-seen.json", as: Bool.self) != true
        refresh()
        // Launched at login: stay quietly in the menu bar. Opened by you: show the window.
        if !launchedAsLoginItem() { showWindow() }
        log("launched")
    }

    func applicationWillTerminate(_ n: Notification) { if running { stopSession() }; savePlan() }

    /// Clicking the Dock icon or opening the app again brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow(); return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func launchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    // MARK: Window

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.055, blue: 0.065, alpha: 1)
            w.contentView = NSHostingView(rootView: PanelView(model: model, actions: PanelActions(
                toggle: { [weak self] in self?.toggle() },
                recalibrate: { [weak self] in self?.calibrate() },
                teachPhone: { [weak self] in self?.teachPhone() },
                forgetPoses: { [weak self] in self?.forgetPhonePoses() },
                preview: { [weak self] in self?.previewAlert() },
                toggleLogin: { [weak self] in self?.toggleLogin() },
                openFolder: { [weak self] in self?.openFolder() },
                addTask: { [weak self] t, m in self?.addTask(t, m) },
                toggleDone: { [weak self] id in self?.toggleDone(id) },
                setCurrent: { [weak self] id in self?.setCurrent(id) },
                deleteTask: { [weak self] id in self?.deleteTask(id) },
                setDayEnd: { [weak self] h in self?.setDayEnd(h) },
                guideSeen: { Store.save(true, "guide-seen.json") },
                toggleLater: { [weak self] id in self?.toggleLater(id) },
                connectNotion: { [weak self] t, l in self?.connectNotion(token: t, link: l) },
                disconnectNotion: { [weak self] in self?.disconnectNotion() },
                syncNotion: { [weak self] in self?.syncNotionNow() },
                pause: { [weak self] m in self?.pause(minutes: m) },
                resume: { [weak self] in self?.resume() },
                moveTask: { [weak self] id, target in self?.moveTask(id, before: target) },
                moveToSection: { [weak self] id, later in self?.moveTask(id, toLater: later) },
                celebrate: { [weak self] in self?.previewCelebration() })))
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Session

    @objc func toggle() { running ? stopSession() : startSession() }

    func startSession() {
        cameraError = nil
        model.message = nil
        engine.resetSession()
        sessionStart = Date()
        lastStats = Stats(); lastTick = Date(); lastPace = Date()
        sessionGood = 0; sessionLost = 0; pendingPassive = 0; tab = nil
        drift.reset()
        if let app = NSWorkspace.shared.frontmostApplication?.localizedName {
            frontApp = app
            drift.activated(app, at: Date().timeIntervalSince1970)
            pollTab()
        }
        watcher.start()
        // Calibrate every session: where you sit (and where your keyboard is) changes day to day.
        beginCalibrationSequence()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        refresh()
        log("session start")
    }

    func stopSession() {
        guard let start = sessionStart else { return }
        pausedAt = nil; pauseUntil = nil
        watcher.stop()
        overlay.hide()
        asker.dismiss()
        creditPassive(asWork: false)
        pendingCalibration = nil
        calibrationQueue = []
        ticker?.invalidate(); ticker = nil
        let s = engine.stats
        let record: [String: Any] = [
            "start": ISO8601DateFormatter().string(from: start),
            "minutes": Int(Date().timeIntervalSince(start) / 60),
            "focusedMin": Int(s.focused / 60), "distractedMin": Int(s.distracted / 60), "breakMin": Int(s.absent / 60),
            "score": model.sessionScore, "cameraScore": s.score, "idleMin": Int(day.idle / 60), "phone": s.phoneEpisodes, "away": s.awayEpisodes, "posture": s.postureEpisodes,
            "longestStreakMin": Int(s.longestStreak / 60),
        ]
        if let d = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), let line = String(data: d, encoding: .utf8) {
            Store.append(line, "sessions.jsonl")
        }
        sessionStart = nil
        savePlan()
        refresh()
        if s.focused + s.distracted >= 60 {
            let p = pace()
            overlay.show(.good, symbol: "flag.checkered", title: "Session done · \(model.sessionScore)% focused",
                         body: "\(Copy.duration(Int(s.focused))) focused. \(p.doneToday) done today, \(p.open) open. \(p.open > 0 ? p.headline : "")", autoHide: 6)
            NSSound(named: "Glass")?.play()
        }
        log("session stop \(record)")
    }

    @objc func calibrate() {
        if !running { startSession(); return }   // a fresh session calibrates anyway
        beginCalibrationSequence()
        refresh()
    }

    /// Main screen first (built-in display if there is one), then each other screen,
    /// then the keyboard. Each card appears on the screen you should look at.
    private func beginCalibrationSequence() {
        let builtIn = NSScreen.screens.first { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                .map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false
        }
        let first = builtIn ?? NSScreen.main
        let others = NSScreen.screens.filter { $0 != first }
        calibrationQueue = [(.screen, first)] + others.map { (.otherScreen, $0) } + [(.keyboard, first)]
        nextCalibrationStep()
    }

    private func nextCalibrationStep() {
        guard !calibrationQueue.isEmpty else { pendingCalibration = nil; return }
        let (step, screen) = calibrationQueue.removeFirst()
        pendingCalibration = step
        let multi = NSScreen.screens.count > 1
        switch step {
        case .screen:
            overlay.show(.info, symbol: "scope", title: multi ? "Look around this screen" : "Look at your screen",
                         body: "Sit the way you want to work and look over this screen. Calibrating…", on: screen)
        case .otherScreen:
            overlay.show(.info, symbol: "display", title: "Now look around this screen",
                         body: "Left side, middle, right side, the way you use it. Calibrating…", on: screen)
            NSSound(named: "Tink")?.play()
        case .keyboard:
            overlay.show(.info, symbol: "keyboard", title: "Now look at your keyboard",
                         body: "Look down at your keys like you do while typing. Calibrating…", on: screen)
            NSSound(named: "Tink")?.play()
        case .phone: break
        }
    }

    @objc func teachPhone() {
        if !running { startSession() }
        overlay.show(.info, symbol: "iphone.gen3", title: "Pick up your phone",
                     body: "In 3 seconds: look at your phone the way you normally do, and hold it for 6 seconds.", autoHide: 3)
        NSSound(named: "Tink")?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.running else { return }
            self.engine.beginCalibration(at: Date().timeIntervalSince1970, seconds: 6, step: .phone)
            self.overlay.show(.info, symbol: "iphone.gen3", title: "Learning your phone pose…",
                              body: "Keep looking at your phone.", autoHide: 6)
            self.refresh()
        }
    }

    @objc func screenSlept() { if running && !paused { watcher.stop(); log("screen sleep, camera paused") } }
    @objc func screenWoke() { if running && !paused { watcher.start(); log("screen wake, camera resumed") } }

    /// Step away on purpose: camera off, nothing counts for or against you.
    func pause(minutes: Int?) {
        guard running, !paused else { return }
        pausedAt = Date()
        pauseUntil = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        watcher.stop()
        overlay.hide()
        asker.dismiss()
        creditPassive(asWork: false)
        pendingCalibration = nil
        calibrationQueue = []
        let back = pauseUntil.map { " Back at \(Pace.clock($0))." } ?? ""
        overlay.show(.info, symbol: "pause.circle.fill", title: "Paused.", body: "Nothing counts until you're back.\(back)", autoHide: 3)
        log("pause \(minutes.map(String.init) ?? "open")")
        refresh()
    }

    @objc func resume() {
        guard let at = pausedAt else { return }
        pausedAt = nil; pauseUntil = nil
        engine.clearMoment()
        lastTick = Date(); lastStats = engine.stats
        drift.reset()
        watcher.start()
        let now = currentTask.map { "Now: \($0.title)." } ?? "Pick a task."
        overlay.show(.good, symbol: "play.circle.fill", title: "Back to it.", body: now, autoHide: 4)
        NSSound(named: "Pop")?.play()
        log("resume after \(Int(Date().timeIntervalSince(at) / 60)) min")
        refresh()
    }

    @objc func pauseMenu(_ sender: NSMenuItem) { pause(minutes: sender.tag == 0 ? nil : sender.tag) }

    func previewCelebration() {
        snow.fall(seconds: 8)
        overlay.show(.good, symbol: "snowflake", title: "This is what an hour looks like.",
                     body: "Every full hour of real focus today gets snow.", autoHide: 6)
        NSSound(named: "Glass")?.play()
    }

    private func cameraFailed(_ msg: String) {
        log("camera error: \(msg)")
        stopSession()
        cameraError = msg
        model.message = msg
        overlay.show(.posture, symbol: "exclamationmark.triangle", title: "\(appName) can't see you", body: msg, autoHide: 6)
        refresh()
        showWindow()
    }

    // MARK: Frames → alerts

    private func handle(_ raw: Frame) {
        guard running, !paused else { return }
        var f = raw
        f.inputIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)

        // Screen step waits for your face; keyboard step starts right away (your face
        // may not be visible looking down, and that's fine).
        if let step = pendingCalibration, f.face || step != .screen {
            pendingCalibration = nil
            engine.beginCalibration(at: f.t, seconds: step == .screen ? 4 : step == .otherScreen ? 6 : 5, step: step)
        }
        let wasDistracted = overlay.showingFocus
        let alerts = engine.process(f) { [weak self] r in self?.calibrationDone(r) }
        for a in alerts { deliver(a) }
        // Back on track: clear the big card and acknowledge it briefly.
        if wasDistracted, case .focused = engine.status {
            overlay.show(.good, symbol: "checkmark", title: "Back on it.", body: "Good. Keep going.", autoHide: 1.6)
        } else if wasDistracted, case .absent = engine.status {
            overlay.hide()
        }
        if f.t - lastLog >= 1 {
            lastLog = f.t
            let r = { (x: Double?) in x.map { String(format: "%.1f", $0) } ?? "-" }
            let r3 = { (x: Double?) in x.map { String(format: "%.3f", $0) } ?? "-" }
            Store.append("\(Int(f.t)) \(statusText) face=\(f.face) body=\(f.body) yaw=\(r(f.yaw)) pitch=\(r(f.pitch)) y=\(r3(f.faceCenterY)) h=\(r3(f.faceHeight)) neck=\(r3(f.neckRatio)) hands=\(f.hands) handTop=\(r3(f.handTopY)) phone=\(String(format: "%.2f", f.phoneConfidence)) idle=\(r(min(f.inputIdle, 999)))", "frames.log")
        }
        refresh()
    }

    private func calibrationDone(_ r: CalibrationResult) {
        switch r {
        case .screen(let b?):
            Store.save(b, "calibration.json")
            log("calibrated screen \(b)")
            nextCalibrationStep()
        case .screen(nil):
            overlay.show(.posture, symbol: "exclamationmark", title: "Couldn't see your face",
                         body: "Face the screen with some light on you. Retrying…", autoHide: 3)
            pendingCalibration = .screen
        case .otherScreen(let ok):
            if ok, let b = engine.baseline { Store.save(b, "calibration.json"); log("calibrated other screen \(b.zones?.last.map { "\($0)" } ?? "")") }
            else { log("other screen calibration failed") }
            nextCalibrationStep()
        case .keyboard(let ok):
            if ok, let b = engine.baseline { Store.save(b, "calibration.json"); log("calibrated keyboard \(b)") }
            let screens = engine.baseline?.zones?.count ?? 1
            overlay.show(.good, symbol: "checkmark", title: ok ? "All set. Get to work." : "Screens calibrated",
                         body: ok ? "I know your \(screens > 1 ? "\(screens) screens" : "screen") and keyboard now. I'll only flag the phone."
                                  : "Couldn't see you at the keyboard; that's OK.", autoHide: 2.5)
            NSSound(named: "Tink")?.play()
            // Then the honest plan check, so the session starts with a target.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.running else { return }
                self.showPace(force: true)
            }
        case .phone(let p?, _):
            Store.save(engine.phonePoses, "phone-poses.json")
            log("phone pose \(p)")
            overlay.show(.good, symbol: "checkmark", title: "Phone pose \(engine.phonePoses.count) learned",
                         body: "Add more if you hold your phone other ways.", autoHide: 3)
            NSSound(named: "Tink")?.play()
        case .phone(nil, let why):
            overlay.show(.posture, symbol: "exclamationmark", title: "Didn't save that pose",
                         body: (why ?? "Couldn't see you.") + " Hold the phone where you really use it, then try again.", autoHide: 5)
        }
        refresh()
    }

    private func deliver(_ a: Alert) {
        log("ALERT \(a.condition.rawValue) \(a.seconds)s #\(a.repeatCount)")
        // Distractions: big card + red screen glow + hard sound, until you're back.
        // Posture: its own smaller amber card in the corner, quiet sound, fades.
        switch a.condition {
        case .posture:
            overlay.show(.posture, symbol: "figure.stand", title: Copy.title(a), body: Copy.body(a), autoHide: 7)
            NSSound(named: "Purr").map { $0.volume = 0.45; $0.play() }
        case .phone:
            overlay.show(.focus, symbol: "iphone.slash", title: Copy.title(a), body: Copy.body(a) + backTo)
            NSSound(named: "Funk")?.play()
        case .away:
            overlay.show(.away, symbol: "eye.trianglebadge.exclamationmark", title: Copy.title(a), body: Copy.body(a) + backTo)
            NSSound(named: "Sosumi")?.play()
        }
    }

    private var backTo: String { currentTask.map { " Back to: \($0.title)." } ?? "" }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }

    // MARK: State → menu bar + window

    private var statusText: String {
        guard running else { return "off" }
        switch engine.status {
        case .focused: return "focused"
        case .absent: return "break"
        case .calibrating: return "calibrating"
        case .distracted(let c): return c.rawValue
        }
    }

    private func refresh() {
        var symbol = "eye.slash", tint: NSColor? = nil, text = ""
        var label = "Off", color = Color.secondary
        if running {
            let secs = Int(Date().timeIntervalSince(sessionStart!))
            text = " \(secs / 60)m"
            model.elapsed = secs
            if paused {
                symbol = "pause.circle"; tint = .systemBlue; color = .blue
                label = pauseUntil.map { "Paused · back at \(Pace.clock($0))" } ?? "Paused"
            } else if pendingCalibration != nil || engine.isCalibrating {
                symbol = "scope"; tint = .systemBlue; label = "Calibrating"; color = .blue
            } else {
                switch engine.status {
                case .focused: symbol = "eye"; label = "Focused"; color = .green
                case .absent: symbol = "cup.and.saucer"; tint = .secondaryLabelColor; label = "On a break"; color = .gray
                case .calibrating: symbol = "scope"; tint = .systemBlue; label = "Calibrating"; color = .blue
                case .distracted(.phone): symbol = "iphone.gen3"; tint = .systemRed; label = "On your phone"; color = .red
                case .distracted(.away): symbol = "eye.trianglebadge.exclamationmark"; tint = .systemOrange; label = "Looking away"; color = .orange
                case .distracted(.posture): symbol = "figure.stand"; tint = .systemYellow; label = "Fix your posture"; color = .yellow
                }
            }
        } else if cameraError != nil {
            symbol = "exclamationmark.triangle"; tint = .systemRed; label = "Camera blocked"; color = .red
        }
        if let b = item.button {
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: appName)
            img?.isTemplate = tint == nil
            b.image = img
            b.contentTintColor = tint
            b.title = text
        }
        model.running = running
        model.paused = paused
        model.state = label
        model.stateColor = color
        model.stateSymbol = running ? symbol : "power"
        model.stats = engine.stats
        model.phonePoses = engine.phonePoses.count
        model.calibrated = engine.baseline != nil
        model.keyboardCalibrated = engine.baseline?.kbPitch != nil
        model.startAtLogin = SMAppService.mainApp.status == .enabled
        let visible = tasks.filter { !$0.done } + tasks.filter { $0.done && ($0.doneAt.map { Calendar.current.isDateInToday($0) } ?? false) }
        if model.tasks != visible { model.tasks = visible }
        model.currentTaskID = currentTask?.id
        let p = pace()
        if model.pace != p { model.pace = p }
        model.dayEndsHour = settings.dayEndsHour
        model.dayFocused = day.focused
        model.sessionScore = sessionGood + sessionLost < 1 ? 100 : Int((sessionGood / (sessionGood + sessionLost) * 100).rounded())
        model.notionConnected = Store.load("notion.json", as: NotionConfig.self) != nil
        let apps = day.apps.sorted { $0.value > $1.value }.prefix(4).map { AppTime(name: $0.key, seconds: $0.value) }
        if model.topApps != apps { model.topApps = apps }
        if !running { model.lastSession = lastSessionSummary() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        func act(_ s: String, _ sel: Selector, _ key: String = "") -> NSMenuItem {
            let i = NSMenuItem(title: s, action: sel, keyEquivalent: key); i.target = self; menu.addItem(i); return i
        }
        let toggleItem = act(running ? "Stop Focus Session" : "Start Focus Session", #selector(toggle), "f")
        toggleItem.keyEquivalentModifierMask = [.control, .option, .command]
        if running {
            if paused { _ = act("Resume", #selector(resume)) }
            else {
                let pm = NSMenuItem(title: "Pause", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for (title, mins) in [("5 min", 5), ("15 min", 15), ("30 min", 30), ("1 hour", 60), ("Until I resume", 0)] {
                    let i = NSMenuItem(title: title, action: #selector(pauseMenu(_:)), keyEquivalent: "")
                    i.target = self; i.tag = mins; sub.addItem(i)
                }
                pm.submenu = sub; menu.addItem(pm)
            }
        }
        menu.addItem(.separator())
        if let t = currentTask { info("Now: \(t.title)") }
        info(pace().headline)
        menu.addItem(.separator())
        if running, let start = sessionStart {
            let s = engine.stats
            info("Session \(Copy.duration(Int(Date().timeIntervalSince(start))))  ·  \(model.sessionScore)% focused")
            info("Phone \(s.phoneEpisodes)×   Looked away \(s.awayEpisodes)×   Posture \(s.postureEpisodes)×")
            info("Now: \(model.state)")
        } else if let err = cameraError {
            info(err)
        } else if let last = lastSessionSummary() {
            info(last)
        }
        menu.addItem(.separator())
        _ = act("Open \(appName) (plan, stats)", #selector(showWindow))
        _ = act("How it works", #selector(showGuide))
        _ = act("Quit \(appName)", #selector(quit), "q")
    }

    private func lastSessionSummary() -> String? {
        guard let text = try? String(contentsOf: home.appendingPathComponent("sessions.jsonl"), encoding: .utf8),
              let line = text.split(separator: "\n").last,
              let d = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let score = d["score"] as? Int, let mins = d["minutes"] as? Int else { return nil }
        return "Last session: \(mins) min, \(score)% focused"
    }

    func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { model.message = "Couldn't change login item: \(error.localizedDescription)" }
        refresh()
    }
    func forgetPhonePoses() {
        engine.phonePoses = []
        Store.save(engine.phonePoses, "phone-poses.json")
        refresh()
    }
    func previewAlert() {
        overlay.show(.focus, symbol: "iphone.slash", title: "Phone down.", body: "This is the phone alert.")
        NSSound(named: "Funk")?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            self?.overlay.show(.away, symbol: "eye.trianglebadge.exclamationmark", title: "Eyes back on the work.", body: "This is the looking-away alert.")
            NSSound(named: "Sosumi")?.play()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
            self?.overlay.show(.posture, symbol: "figure.stand", title: "Posture check", body: "And this is a posture nudge.", autoHide: 4)
        }
    }
    func openFolder() { NSWorkspace.shared.open(home) }
    @objc func showGuide() { model.showGuide = true; showWindow() }
    @objc func quit() { NSApp.terminate(nil) }

    // MARK: Plan

    /// The task you're on: the one you picked, else the first open "now" task.
    private var currentTask: TodoTask? {
        tasks.first { $0.id == chosenTask && !$0.done } ?? tasks.first { !$0.done && !$0.later }
    }

    private func pace() -> Pace {
        Pace.compute(tasks: tasks, now: Date(), end: Pace.endOfDay(hour: settings.dayEndsHour), focusRatio: day.focusRatio)
    }

    private func savePlan() {
        Store.save(tasks, "tasks.json")
        Store.save(day, "today.json")
        lastSave = Date()
    }

    func addTask(_ title: String, _ minutes: Int) {
        tasks.append(TodoTask(title: title, estimateMin: minutes))
        savePlan(); refresh()
    }

    func setCurrent(_ id: UUID) {
        chosenTask = id
        // The task you're on moves to the top of "Now".
        if let i = tasks.firstIndex(where: { $0.id == id }) {
            var t = tasks.remove(at: i); t.later = false; tasks.insert(t, at: 0)
        }
        savePlan(); refresh()
    }

    /// Drag-and-drop reorder: put `id` just before `target`, in the target's section.
    func moveTask(_ id: UUID, before target: UUID) {
        guard id != target, let from = tasks.firstIndex(where: { $0.id == id }),
              let tgt = tasks.first(where: { $0.id == target }) else { return }
        var t = tasks.remove(at: from)
        if !tgt.done && !t.done { t.later = tgt.later }
        tasks.insert(t, at: tasks.firstIndex { $0.id == target } ?? tasks.count)
        if t.later && chosenTask == id { chosenTask = nil }
        savePlan(); refresh()
    }

    /// Dropped on a section header: top of Now, or top of Later today.
    func moveTask(_ id: UUID, toLater later: Bool) {
        guard let from = tasks.firstIndex(where: { $0.id == id }), !tasks[from].done else { return }
        var t = tasks.remove(at: from)
        t.later = later
        tasks.insert(t, at: tasks.firstIndex { !$0.done && $0.later == later } ?? tasks.count)
        if later && chosenTask == id { chosenTask = nil }
        savePlan(); refresh()
    }

    func toggleLater(_ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].later.toggle()
        if tasks[i].later && chosenTask == id { chosenTask = nil }
        savePlan(); refresh()
    }

    func deleteTask(_ id: UUID) {
        tasks.removeAll { $0.id == id }
        if chosenTask == id { chosenTask = nil }
        savePlan(); refresh()
    }

    func toggleDone(_ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].done.toggle()
        tasks[i].doneAt = tasks[i].done ? Date() : nil
        let t = tasks[i]
        if t.done {
            if chosenTask == id { chosenTask = nil }
            let open = tasks.filter { !$0.done }
            let (title, body) = PlanCopy.taskDone(t, next: open.first { !$0.later } ?? open.first, left: open.count)
            overlay.show(.good, symbol: "checkmark.seal.fill", title: title, body: body, autoHide: 4)
            snow.fall(seconds: 3, heavy: false)
            NSSound(named: "Glass")?.play()
        }
        if let page = t.notionID { pushNotionDone(page, done: t.done) }
        savePlan(); refresh()
    }

    func setDayEnd(_ hour: Double) {
        settings.dayEndsHour = hour
        Store.save(settings, "config.json")
        refresh()
    }

    // MARK: Notion

    private var notionSchema: NotionSchema?
    private var lastNotionSync = Date.distantPast

    func connectNotion(token: String, link: String) {
        guard let id = Notion.databaseID(from: link) else { model.notionStatus = NotionError.badLink.errorDescription; return }
        let cfg = NotionConfig(token: token.trimmingCharacters(in: .whitespacesAndNewlines), database: id)
        model.notionStatus = "Connecting…"
        syncNotion(cfg) { [weak self] ok in
            guard let self, ok else { return }
            Store.save(cfg, "notion.json")
            chmod(home.appendingPathComponent("notion.json").path, 0o600)
            self.model.showNotion = false
        }
    }

    func disconnectNotion() {
        try? FileManager.default.removeItem(at: home.appendingPathComponent("notion.json"))
        notionSchema = nil
        // Keep the tasks, just stop syncing them.
        for i in tasks.indices { tasks[i].notionID = nil }
        model.notionStatus = nil
        savePlan(); refresh()
    }

    func syncNotionNow() {
        guard let cfg = Store.load("notion.json", as: NotionConfig.self) else { model.showNotion = true; return }
        syncNotion(cfg)
    }

    private func syncNotion(_ cfg: NotionConfig, done: ((Bool) -> Void)? = nil) {
        lastNotionSync = Date()
        Task {
            do {
                let (schema, items) = try await Notion.fetch(cfg)
                DispatchQueue.main.async {
                    self.notionSchema = schema
                    let added = self.mergeNotion(items)
                    self.model.notionStatus = "Synced \(Pace.clock(Date()))" + (added > 0 ? " · \(added) new" : "")
                    self.log("notion sync: \(items.count) pages, \(added) new")
                    done?(true)
                    self.savePlan(); self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.model.notionStatus = error.localizedDescription
                    self.log("notion sync failed: \(error)")
                    done?(false)
                    self.refresh()
                }
            }
        }
    }

    /// Notion is the source of truth for titles, estimates and done state; your
    /// time spent and Now/Later choice stay here. Returns how many tasks are new.
    private func mergeNotion(_ items: [NotionItem]) -> Int {
        var seen = Set<String>(), added = 0
        for it in items {
            let plan = Notion.plan(it)
            guard plan.include else { continue }
            seen.insert(it.id)
            if let i = tasks.firstIndex(where: { $0.notionID == it.id }) {
                tasks[i].title = it.title
                if let m = it.minutes { tasks[i].estimateMin = m }
                if it.done && !tasks[i].done { tasks[i].done = true; tasks[i].doneAt = Date() }
                if let at = plan.at, tasks[i].at != at { tasks[i].at = at; if at > Date() { tasks[i].later = true } }
            } else if !it.done {
                // New from Notion: lands in "Later today" until you pick it (or its time comes).
                tasks.append(TodoTask(title: it.title, estimateMin: it.minutes ?? 30, later: true, at: plan.at, notionID: it.id))
                added += 1
            }
        }
        // Gone from Notion (deleted, or moved to another day): drop the open copy.
        tasks.removeAll { t in t.notionID.map { !seen.contains($0) } == true && !t.done }
        return added
    }

    private func pushNotionDone(_ page: String, done: Bool) {
        guard let cfg = Store.load("notion.json", as: NotionConfig.self), let schema = notionSchema else { return }
        Task {
            do { try await Notion.setDone(page, done: done, schema: schema, cfg: cfg) }
            catch { DispatchQueue.main.async { self.model.notionStatus = "Couldn't update Notion: \(error.localizedDescription)" } }
        }
    }

    /// Every 30s, session or not: Notion sync (10 min), timed-task reminders.
    @objc private func planTick() {
        if Store.load("notion.json", as: NotionConfig.self) != nil, Date().timeIntervalSince(lastNotionSync) >= 600 { syncNotionNow() }
        let now = Date()
        for i in tasks.indices where !tasks[i].done && tasks[i].later {
            guard let at = tasks[i].at, at <= now, now.timeIntervalSince(at) < 3600, !reminded.contains(tasks[i].id) else { continue }
            reminded.insert(tasks[i].id)
            tasks[i].later = false
            if quietOrIdle {
                overlay.show(.info, symbol: "alarm", title: "\(Pace.clock(at)): \(tasks[i].title)",
                             body: "Scheduled for now. Wrap up what you're on, then switch.", autoHide: 8)
                NSSound(named: "Tink")?.play()
            }
            savePlan()
        }
        if !running { refresh() }
    }

    // MARK: What you're doing (app / site / page)

    private var frontApp: String?
    private var tab: (host: String, title: String)?
    private var lastTabPoll = Date.distantPast
    private var verdicts = Verdicts()
    private var pendingPassive = 0.0
    private var askedAt: [String: Date] = [:]
    private let asker = Asker()
    private var sessionGood = 0.0, sessionLost = 0.0
    private var reminded: Set<UUID> = []

    /// What drift tracks: a site host in a browser (once known), else the app name.
    private var activityLabel: String? { tab?.host ?? frontApp }
    /// What "Is this work?" answers are stored against.
    private var activityKey: String? {
        if let tab { return "site:\(tab.host)|\(tab.title)" }
        return frontApp.map { "app:\($0)" }
    }
    private var activityName: String {
        if let tab { return tab.title.isEmpty ? tab.host : "\(tab.host): \(tab.title)" }
        return frontApp ?? "this"
    }

    @objc func appActivated(_ n: Notification) {
        guard let app = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.localizedName else { return }
        frontApp = app
        tab = nil
        guard running else { return }
        if app == appName { return }   // looking at Committed itself isn't a switch
        drift.activated(app, at: Date().timeIntervalSince1970)
        if Browser.isBrowser(app) { pollTab() }
        afterActivityChange()
    }

    private func pollTab() {
        guard let app = frontApp, Browser.isBrowser(app) else { return }
        lastTabPoll = Date()
        Browser.activeTab(app) { [weak self] url, title in
            guard let self, self.running, self.frontApp == app else { return }
            let host = Verdicts.host(url) ?? app
            let changed = self.tab?.host != host || self.tab?.title != title
            self.tab = (host, title)
            if changed {
                if self.drift.current != host { self.drift.activated(host, at: Date().timeIntervalSince1970) }
                self.afterActivityChange()
            }
        }
    }

    /// Left something distracting (or it turned out to be work): clear the cards.
    private func afterActivityChange() {
        if asker.isShowing, asker.key != activityKey { asker.dismiss() }
        let fine = !drift.inDistraction || (activityKey.map(verdicts.isWork) ?? false)
        if overlay.showingDrift && driftCardIsApp && fine {
            driftCardIsApp = false
            overlay.show(.good, symbol: "checkmark", title: "Back on it.", body: currentTask.map { "Good. \($0.title)." } ?? "Good. Keep going.", autoHide: 1.6)
        }
    }

    /// Ask "Is this work?" about what's on screen. `passive`: you've been still,
    /// not in a distracting app. Answers are remembered.
    private func askIsWork(passive: Bool) {
        guard let key = activityKey, !asker.isShowing else { return }
        if let t = askedAt[key], Date().timeIntervalSince(t) < 600 { return }   // asked recently, no answer
        askedAt[key] = Date()
        let isPage = tab != nil
        let site = tab?.host
        var buttons = ["Yes, it's work", "No"]
        if isPage, let site { buttons.insert("All of \(site) is work", at: 1) }
        let what = activityName
        let detail = passive
            ? "No keyboard or mouse for \(Int(settings.passiveAfter / 60)) min. You're on \(what). Watching or reading for work?"
            : "\(what) usually isn't work. Is this one?"
        asker.ask(key: key, symbol: passive ? "hourglass" : "questionmark.bubble", title: passive ? "Still working?" : "Is this work?",
                  detail: detail, buttons: buttons) { [weak self] choice in
            guard let self else { return }
            let no = buttons.count - 1
            switch choice {
            case .some(let c) where c != no:
                self.verdicts.work.insert(c == 0 ? key : "site:\(site ?? "")")
                Store.save(self.verdicts, "verdicts.json")
                self.creditPassive(asWork: true)
                self.log("verdict work \(c == 0 ? key : "site:\(site ?? "")")")
                self.overlay.show(.good, symbol: "checkmark", title: "Got it. Counting it.", body: "I won't ask about this again.", autoHide: 2)
            case .some:
                self.verdicts.markNotWork(key, today: DayLog.key())
                Store.save(self.verdicts, "verdicts.json")
                self.creditPassive(asWork: false)
                self.log("verdict not work \(key)")
                self.showDrift(title: "Then close it.", body: self.currentTask.map { "Back to: \($0.title)." } ?? "Pick one task and start.", isApp: true)
            case .none:
                self.log("verdict no answer \(key)")
            }
        }
        NSSound(named: "Tink")?.play()
    }

    private func creditPassive(asWork: Bool) {
        guard pendingPassive > 0 else { return }
        if asWork { credit(pendingPassive) } else { day.idle += pendingPassive; sessionLost += pendingPassive }
        pendingPassive = 0
    }

    /// Real work time: today, this session, and the task you're on.
    private func credit(_ secs: Double) {
        day.focused += secs; sessionGood += secs
        guard let id = currentTask?.id, let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].spentSec += secs
        if tasks[i].overEstimate && !overNudged.contains(id) && quiet {
            overNudged.insert(id)
            overlay.show(.info, symbol: "hourglass", title: "Past your estimate",
                         body: "\(tasks[i].title) passed its \(Pace.hm(tasks[i].estimateMin)) guess. Finish it or split it.", autoHide: 6)
        }
    }

    private func showDrift(title: String, body: String, isApp: Bool, symbol: String = "figure.run") {
        guard !overlay.showingFocus else { return }
        driftCardIsApp = isApp
        overlay.show(.drift, symbol: symbol, title: title, body: body, autoHide: isApp ? nil : 6)
        NSSound(named: "Basso")?.play()
    }

    /// Once a second during a session: credit time, check drift, idleness, pace, celebrations.
    private func tick() {
        guard running else { refresh(); return }
        let now = Date()
        if paused {
            lastTick = now
            if let u = pauseUntil, now >= u { resume() } else { refresh() }
            return
        }
        let dt = min(5, now.timeIntervalSince(lastTick)); lastTick = now
        if day.day != DayLog.key() { savePlan(); day = DayLog(day: DayLog.key()) }
        if let app = frontApp, Browser.isBrowser(app), now.timeIntervalSince(lastTabPoll) >= 3 { pollTab() }

        let s = engine.stats
        let df = max(0, s.focused - lastStats.focused), dd = max(0, s.distracted - lastStats.distracted)
        lastStats = s
        day.distracted += dd; sessionLost += dd
        if let label = activityLabel { day.apps[label, default: 0] += dt }

        // The camera says "looking at the screen". What's on the screen decides if that's work.
        let key = activityKey
        let confirmedWork = key.map(verdicts.isWork) ?? false
        let idleInput = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if drift.inDistraction && !confirmedWork {
            day.distracted += df; sessionLost += df
        } else if idleInput >= settings.passiveAfter && !confirmedWork {
            // Still for a while: could be a work video, could be the PC left running. Hold the time until you say.
            pendingPassive += df
            if df > 0 && !asker.isShowing { askIsWork(passive: true) }
            if pendingPassive >= 900 { creditPassive(asWork: false) }   // 15 min unanswered: not counted
        } else {
            if pendingPassive > 0 && idleInput < 5 { creditPassive(asWork: true) }   // back at the keys: you were reading
            credit(df)
        }

        // Running away on the Mac.
        if let a = drift.tick(at: now.timeIntervalSince1970) {
            switch a.kind {
            case .hopping:
                showDrift(title: PlanCopy.driftTitle(a), body: PlanCopy.driftBody(a, task: currentTask?.title), isApp: false, symbol: "arrow.triangle.swap")
                log("DRIFT hopping switches=\(a.switches)")
            case .app:
                if confirmedWork { break }
                if let k = key, !verdicts.isNotWork(k, today: DayLog.key()), askedAt[k] == nil || now.timeIntervalSince(askedAt[k]!) >= 600 {
                    askIsWork(passive: false)
                } else if !asker.isShowing {
                    showDrift(title: PlanCopy.driftTitle(a), body: PlanCopy.driftBody(a, task: currentTask?.title), isApp: true)
                    log("DRIFT \(a.kind) \(a.seconds)s")
                }
            }
        }

        // Every full hour of focus today: a real acknowledgement.
        let hours = Int(day.focused / 3600)
        if hours > day.celebrated && quiet {
            day.celebrated = hours
            let p = pace()
            snow.fall(seconds: 10)
            overlay.show(.good, symbol: "snowflake", title: PlanCopy.hourTitle(hours),
                         body: "\(hours)h of real focus today. \(p.open == 0 ? "List is clear." : p.headline)", autoHide: 8)
            NSSound(named: "Glass")?.play()
            log("CELEBRATE \(hours)h")
        }

        // Pace check-in, only when you're behind.
        if now.timeIntervalSince(lastPace) >= settings.paceEvery {
            lastPace = now
            showPace(force: false)
        }
        if now.timeIntervalSince(lastSave) >= 30 { savePlan() }
        refresh()
    }

    private var quietOrIdle: Bool { !running || quiet }

    /// No big card up right now, so a small one won't bury an alert.
    private var quiet: Bool { !overlay.showingFocus && !overlay.showingDrift && pendingCalibration == nil && !engine.isCalibrating }

    private func showPace(force: Bool) {
        let p = pace()
        guard quiet, force || [.behind, .wayBehind, .overtime].contains(p.level) else { return }
        let symbol = p.level == .onPace || p.level == .clear ? "gauge.with.needle" : p.level == .empty ? "list.bullet.clipboard" : "exclamationmark.triangle.fill"
        let next = currentTask.map { " Now: \($0.title)." } ?? ""
        overlay.show(.info, symbol: symbol, title: p.headline, body: p.detail + next, autoHide: 8)
    }

    // MARK: Global hotkey ⌃⌥⌘F (Carbon hotkeys need no Accessibility permission)

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx!).takeUnretainedValue()
            DispatchQueue.main.async { me.toggle() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x434D5444), id: 1)   // 'CMTD'
        RegisterEventHotKey(UInt32(kVK_ANSI_F), UInt32(controlKey | optionKey | cmdKey), id,
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    func log(_ s: String) {
        Store.append("\(ISO8601DateFormatter().string(from: Date())) \(s)", "committed.log")
    }
}

@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        // Standard app menu so ⌘Q / ⌘W work in the window.
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        app.mainMenu = main
        app.run()
    }
}
