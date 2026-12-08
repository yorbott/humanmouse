import AppKit
import CoreGraphics
import SwiftUI

enum SidebarSection: Hashable {
    case move, calibrate, analyse, blindTest
}

enum ProfileChoice: String, CaseIterable, Identifiable {
    case standard, relaxed, precise, fast, trackpad, mine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Standaard"
        case .relaxed: return "Ontspannen"
        case .precise: return "Precies"
        case .fast: return "Snel"
        case .trackpad: return "Trackpad"
        case .mine: return "Mijn profiel"
        }
    }
}

/// Thread-safe stop flag shared with the playback thread.
final class StopFlag {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

final class AppModel: ObservableObject {
    // Navigation
    @Published var section: SidebarSection? = .move

    // Profile settings
    @Published var choice: ProfileChoice = .standard
    @Published var speed: Double = 1.0
    @Published var targetWidth: Double = 24
    @Published var useCustomRate = false
    @Published var rate: Double = 125
    @Published var leftHanded = false
    /// Optional behaviours for demo and idle mode, each remembered.
    @Published var stayInArea = UserDefaults.standard.bool(forKey: "stayInArea") {
        didSet { UserDefaults.standard.set(stayInArea, forKey: "stayInArea") }
    }
    @Published var allowClicks = UserDefaults.standard.bool(forKey: "allowClicks") {
        didSet { UserDefaults.standard.set(allowClicks, forKey: "allowClicks") }
    }
    @Published var allowMiddleDrag = UserDefaults.standard.bool(forKey: "allowMiddleDrag") {
        didSet { UserDefaults.standard.set(allowMiddleDrag, forKey: "allowMiddleDrag") }
    }
    @Published var allowScroll = UserDefaults.standard.bool(forKey: "allowScroll") {
        didSet { UserDefaults.standard.set(allowScroll, forKey: "allowScroll") }
    }

    var wanderOptions: WanderOptions {
        WanderOptions(stayInArea: stayInArea, clicks: allowClicks, middleDrag: allowMiddleDrag, scroll: allowScroll)
    }

    /// Keep moving when the screen would go to sleep (which keeps it awake). Off: idle mode
    /// stops when macOS would turn the display off or start the screen saver.
    @Published var keepAwake = UserDefaults.standard.bool(forKey: "keepAwake") {
        didSet { UserDefaults.standard.set(keepAwake, forKey: "keepAwake") }
    }
    /// Start hidden in the menu bar when you log in.
    @Published var startAtLogin = LoginItem.isEnabled {
        didSet {
            guard startAtLogin != oldValue else { return }
            do {
                try LoginItem.setEnabled(startAtLogin)
            } catch {
                status = "Starten bij inloggen instellen mislukt: \(error.localizedDescription)"
            }
        }
    }
    /// When idle mode stopped to let the screen rest; it waits for the user before starting again.
    private var restedAt: Date?

    /// Tempo and target size drift slowly around the slider values while moving.
    @Published var slowVariation = UserDefaults.standard.object(forKey: "slowVariation") as? Bool ?? true {
        didSet { UserDefaults.standard.set(slowVariation, forKey: "slowVariation"); regeneratePreview() }
    }

    // Randomness (Bewegen › Willekeur), each remembered.
    static let randomnessDefaults: [String: Double] = [
        "tempoDrift": 0.12, "sizeDrift": 0.35, "driftSeconds": 45, "driftRestless": 0.7,
        "widthSpread": 3.3, "moveTempoSpread": 0,
    ]
    private static func stored(_ key: String) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? randomnessDefaults[key]!
    }
    private func store(_ value: Double, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        regeneratePreview()
    }
    /// How far the tempo drifts from the setting (log-scale SD).
    @Published var tempoDrift = AppModel.stored("tempoDrift") { didSet { store(tempoDrift, "tempoDrift") } }
    /// How far the target size drifts (log-scale SD).
    @Published var sizeDrift = AppModel.stored("sizeDrift") { didSet { store(sizeDrift, "sizeDrift") } }
    /// Seconds over which the tempo changes noticeably (target size takes twice as long).
    @Published var driftSeconds = AppModel.stored("driftSeconds") { didSet { store(driftSeconds, "driftSeconds") } }
    /// How much the speed of that change varies itself.
    @Published var driftRestless = AppModel.stored("driftRestless") { didSet { store(driftRestless, "driftRestless") } }
    /// Largest / smallest target size in the demo and automatic movement.
    @Published var widthSpread = AppModel.stored("widthSpread") { didSet { store(widthSpread, "widthSpread") } }
    /// Extra tempo difference from one movement to the next (log-scale SD).
    @Published var moveTempoSpread = AppModel.stored("moveTempoSpread") { didSet { store(moveTempoSpread, "moveTempoSpread") } }

    var randomnessIsDefault: Bool {
        abs(tempoDrift - 0.12) < 1e-9 && abs(sizeDrift - 0.35) < 1e-9 && abs(driftSeconds - 45) < 1e-9
            && abs(driftRestless - 0.7) < 1e-9 && abs(widthSpread - 3.3) < 1e-9 && abs(moveTempoSpread) < 1e-9
    }

    func resetRandomness() {
        tempoDrift = 0.12
        sizeDrift = 0.35
        driftSeconds = 45
        driftRestless = 0.7
        widthSpread = 3.3
        moveTempoSpread = 0
    }

    /// The slow drift as set under Willekeur.
    var variationSettings: SlowVariation {
        SlowVariation(tempoSD: tempoDrift, tempoTau: driftSeconds, sizeSD: sizeDrift, sizeTau: driftSeconds * 2,
                      paceSD: driftRestless, paceTau: max(150, driftSeconds * 3))
    }

    /// Target sizes for the demo and automatic movement: around the Doelgrootte setting,
    /// from smallest to largest as wide as `widthSpread`.
    var wanderWidths: ClosedRange<Double> {
        let half = widthSpread.squareRoot()
        let low = max(6, targetWidth / half)
        return low...max(low + 1, min(400, targetWidth * half))
    }

    // Actions
    @Published var guardEnabled = true
    @Published var demoCount = 8
    @Published var moveX: Double = 800
    @Published var moveY: Double = 450

    // State
    @Published private(set) var personal: HumanProfile? = ProfileStore.loadPersonal()
    /// Your saved movements; profile "mine" builds its movements from them.
    @Published private(set) var personalLibrary: MotionLibrary? = ProfileStore.loadPersonalLibrary()
    /// How many movements are saved for Mijn profiel.
    @Published private(set) var savedMovementCount: Int =
        (try? TrialRecording.load(from: ProfileStore.personalRecordingURL))?.trials.count ?? 0
    @Published private(set) var isRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var isAnalysing = false
    @Published var status = "Klaar"
    @Published private(set) var trusted = MacMouseDriver.isTrusted(prompt: false)
    @Published private(set) var preview: [[TrajectorySample]] = []
    @Published private(set) var report: FitReport?
    @Published private(set) var reportSource = ""
    /// The movements behind the current report, for "Exporteer opname…".
    @Published private(set) var lastTrials: [Trial] = []
    /// Click and scroll counts belonging to the last analysis, if it had any.
    @Published private(set) var lastHabits: InputHabits?
    /// Whether lastTrials/lastHabits are the saved movements themselves.
    private var lastIsSaved = false
    @Published var freeSeconds: Double = 60

    // Idle mode
    @Published var idleEnabled = UserDefaults.standard.bool(forKey: "idleEnabled") {
        didSet {
            UserDefaults.standard.set(idleEnabled, forKey: "idleEnabled")
            updateIdleWatcher()
        }
    }
    @Published var idleMinutes: Double = {
        let saved = UserDefaults.standard.double(forKey: "idleMinutes")
        return saved > 0 ? saved : 2
    }() {
        didSet { UserDefaults.standard.set(idleMinutes, forKey: "idleMinutes") }
    }
    @Published private(set) var idleActive = false
    /// Set by the calibration model, so idle mode never interferes with calibrating.
    var isCalibrating: () -> Bool = { false }

    private let stopFlag = StopFlag()
    private var idleTimer: Timer?
    private var activityToken: NSObjectProtocol?
    private var statusBar: StatusBarController?
    private var hotKey: HotKey?
    /// Updates the app from the folder it was built from.
    let updater = Updater()
    /// Whether the system-wide shortcut could be registered (another app may own it).
    @Published private(set) var hotKeyAvailable = false
    private var mainWindow: NSWindow?

    init() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: Notification.Name("com.apple.screensaver.didstart"), object: nil, queue: .main) { _ in
            ScreenWatch.shared.screensaverRunning = true
        }
        center.addObserver(forName: Notification.Name("com.apple.screensaver.didstop"), object: nil, queue: .main) { _ in
            ScreenWatch.shared.screensaverRunning = false
        }
        updateIdleWatcher()
        // Keep the login item pointing at this copy of the app, wherever it is now.
        if startAtLogin { try? LoginItem.write() }
    }
    private var freeRecorder: MouseRecorder?
    private var freeStarted = Date()

    static let previewOrigin = Vec2(0, 0)
    static let previewTarget = Vec2(900, 320)

    var effectiveProfile: HumanProfile {
        var p: HumanProfile
        switch choice {
        case .standard: p = .standard
        case .relaxed: p = .relaxed
        case .precise: p = .precise
        case .fast: p = .fast
        case .trackpad: p = .trackpad
        case .mine: p = personal ?? .standard
        }
        p.speedFactor *= speed
        if useCustomRate { p.pollingRate = rate }
        if choice != .mine { p.handedness = leftHanded ? -1 : 1 }
        return p
    }

    /// The recorded movements to generate from: only for "Mijn profiel".
    var effectiveLibrary: MotionLibrary? {
        choice == .mine ? personalLibrary : nil
    }

    // MARK: Permission

    func refreshTrust(prompt: Bool = false) {
        trusted = MacMouseDriver.isTrusted(prompt: prompt)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Preview

    func regeneratePreview() {
        let session = MotionSession(profile: effectiveProfile, library: effectiveLibrary)
        session.moveTempoSD = moveTempoSpread
        let origin = AppModel.previewOrigin
        let target = AppModel.previewTarget
        let varies = slowVariation
        let drift = variationSettings
        preview = (0..<5).map { _ in
            // Each line at its own moment of the slow drift, so the sliders show their effect.
            if varies { session.enableSlowVariation(drift) }
            return [TrajectorySample(t: 0, position: origin)] + session.move(from: origin, to: target, targetWidth: targetWidth)
        }
    }

    // MARK: Playback

    func runDemo() {
        let count = demoCount
        let width = targetWidth
        let widths = wanderWidths
        let options = wanderOptions
        perform("Demo") { driver, session, progress in
            try IdleWander.run(driver: driver, session: session, options: options, style: .demo,
                               widthRange: widths, steps: count) { i in
                if let v = session.variation {
                    progress(String(format: "Demo %ld van %ld… (nu tempo %.2f×, doelgrootte %.0f pt)",
                                    i, count, session.profile.speedFactor * v.tempo, width * v.size))
                } else {
                    progress("Demo \(i) van \(count)…")
                }
            }
        }
    }

    func moveToPoint(click: Bool) {
        let target = Vec2(moveX, moveY)
        let width = targetWidth
        perform(click ? "Bewegen en klikken" : "Bewegen") { driver, session, _ in
            let start = driver.syncCursor()
            try driver.play(session.move(from: start, to: target, targetWidth: width))
            if click {
                try driver.play(session.hover(at: driver.cursor, duration: session.preClickDwell()))
                try driver.press(.left)
                try driver.play(session.hover(at: driver.cursor, duration: session.clickHold()))
                try driver.release(.left)
            }
        }
    }

    func stop() {
        stopFlag.value = true
    }

    /// Lets the user point at a spot: after 3 seconds the cursor position is taken.
    func capturePosition() {
        for remaining in stride(from: 3, through: 1, by: -1) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(3 - remaining)) { [weak self] in
                self?.status = "Wijs het punt aan met de cursor… \(remaining)"
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self else { return }
            let p = MacMouseDriver.currentLocation()
            self.moveX = Double(p.x).rounded()
            self.moveY = Double(p.y).rounded()
            self.status = String(format: "Punt vastgelegd: (%.0f, %.0f)", self.moveX, self.moveY)
        }
    }

    private func perform(_ title: String, idle: Bool = false, _ work: @escaping (MacMouseDriver, MotionSession, @escaping (String) -> Void) throws -> Void) {
        // Idle mode starts by itself, so it never pops up a permission dialog.
        refreshTrust(prompt: !idle)
        guard trusted else {
            status = "Geen toestemming: zet HumanMouse aan onder Toegankelijkheid."
            return
        }
        guard !isRunning else { return }
        isRunning = true
        updateActivity()
        idleActive = idle
        status = "\(title)…"
        stopFlag.value = false

        let profile = effectiveProfile
        let library = effectiveLibrary
        let varies = slowVariation
        let drift = variationSettings
        let moveSpread = moveTempoSpread
        let keepAwake = self.keepAwake
        let guardOn = guardEnabled || idle
        let flag = stopFlag
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let driver = MacMouseDriver()
            driver.guardEnabled = guardOn
            if idle {
                // Typing, or a click or scroll that is not our own, also means the user is back.
                driver.shouldStop = { [weak driver] in
                    flag.value || (driver?.userIsBack() ?? false) || ScreenWatch.shared.screenLocked()
                        || (!keepAwake && ScreenWatch.shared.screenResting())
                }
            } else {
                driver.shouldStop = { flag.value }
            }
            let session = MotionSession(profile: profile, library: library)
            if varies { session.enableSlowVariation(drift) }
            session.moveTempoSD = moveSpread
            let progress: (String) -> Void = { text in
                DispatchQueue.main.async { self?.status = text }
            }
            // Idle mode only returns normally when it stopped to let the screen sleep.
            var message = idle ? "Automatisch bewegen gestopt: het scherm mag nu gaan sluimeren" : "\(title): klaar"
            do {
                try work(driver, session, progress)
            } catch DriverError.cancelled {
                message = idle ? "Welkom terug: automatisch bewegen gestopt" : "Gestopt"
            } catch DriverError.userTookOver {
                message = idle ? "Welkom terug: automatisch bewegen gestopt" : "Gestopt: je bewoog zelf de muis"
            } catch {
                message = "Fout: \(error)"
            }
            driver.releaseHeldButton()
            DispatchQueue.main.async {
                self?.isRunning = false
                self?.updateActivity()
                self?.idleActive = false
                self?.status = message
            }
        }
    }

    // MARK: Idle mode

    private func updateIdleWatcher() {
        idleTimer?.invalidate()
        idleTimer = nil
        updateActivity()
        guard idleEnabled else {
            if idleActive { stop() }
            return
        }
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.checkIdle() }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    /// Keeps macOS from putting the app in App Nap while it has work to do. Without this,
    /// once the window is out of sight (another desktop, minimised, behind other windows),
    /// the idle check is throttled to minutes and playback timing gets choppy.
    private func updateActivity() {
        let needed = idleEnabled || isRunning
        if needed && activityToken == nil {
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "HumanMouse: inactiviteit bewaken en bewegingen precies op tijd afspelen")
        } else if !needed, let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func checkIdle() {
        guard idleEnabled, !isRunning, !isRecording, !isCalibrating() else { return }
        // Never behind a locked screen; and, unless asked to keep it awake, not on a resting one.
        guard !ScreenWatch.shared.screenLocked() else { return }
        if !keepAwake && ScreenWatch.shared.screenResting() { return }
        if let rested = restedAt {
            // Stopped to let the screen sleep: only start again after the user was back.
            guard UserActivity.secondsIdle() < Date().timeIntervalSince(rested) else { return }
            restedAt = nil
            return
        }
        guard UserActivity.secondsIdle() >= idleMinutes * 60 else { return }
        refreshTrust()
        guard trusted else { return }
        let minutes = Int(idleMinutes)
        let options = wanderOptions
        let widths = wanderWidths
        // Our own movement counts as activity for macOS, so the screen would never sleep.
        // Unless asked to keep it awake, stop when macOS would have let it rest.
        var deadline: Date? = nil
        if !keepAwake, let timeout = ScreenWatch.restTimeout() {
            let remaining = timeout - UserActivity.secondsIdle()
            guard remaining > 5 else {
                restedAt = Date()
                return
            }
            deadline = Date().addingTimeInterval(remaining)
        }
        perform("Automatisch bewegen", idle: true) { [weak self] driver, session, progress in
            progress("Automatisch bewegen (\(minutes) min geen activiteit). Beweeg de muis of typ om te stoppen.")
            if let deadline = deadline {
                let previous = driver.shouldStop
                driver.shouldStop = { previous?() == true || Date() >= deadline }
            }
            do {
                try IdleWander.run(driver: driver, session: session, options: options, style: .idle,
                                   widthRange: widths)
            } catch DriverError.cancelled where deadline.map({ Date() >= $0 }) ?? false {
                DispatchQueue.main.async { self?.restedAt = Date() }
                // Returning normally ends with the message below.
            }
        }
    }

    // MARK: Menu bar and window

    func installStatusItem() {
        applyAppIcon()
        if statusBar == nil { statusBar = StatusBarController(model: self) }
        updater.startAutomaticChecks()
        if hotKey == nil {
            hotKey = HotKey { [weak self] in self?.toggleIdleFromShortcut() }
            hotKeyAvailable = hotKey != nil
        }
    }

    /// ⌃⌥⌘I: automatic movement on or off, with a sound, since the window is often hidden.
    func toggleIdleFromShortcut() {
        idleEnabled.toggle()
        if !idleEnabled && isRunning { stop() }
        NSSound(named: idleEnabled ? "Tink" : "Pop")?.play()
        status = idleEnabled ? "Automatisch bewegen staat aan (\(HotKey.display))" : "Automatisch bewegen staat uit (\(HotKey.display))"
    }

    /// Sets the Dock icon from the bundled icon file. The Dock normally reads it from
    /// Info.plist, but macOS caches icons, so a rebuilt app could keep showing a blank icon.
    private func applyAppIcon() {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
    }

    func attach(window: NSWindow) {
        guard mainWindow !== window else { return }
        window.isReleasedWhenClosed = false
        let first = mainWindow == nil
        mainWindow = window
        if first && LoginItem.launchedAtLogin {
            // Started at login: stay out of the way, in the menu bar.
            DispatchQueue.main.async { window.orderOut(nil) }
        }
    }

    /// HumanMouse › Instellingen…, also from the menu bar panel.
    func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 13, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
        }
    }

    // MARK: Learning

    func startFreeRecording() {
        guard !isRecording else { return }
        let recorder = MouseRecorder(recordsInput: true)
        recorder.begin()
        freeRecorder = recorder
        freeStarted = Date()
        isRecording = true
        tick()
    }

    private func tick() {
        guard isRecording else { return }
        let remaining = Int((freeSeconds - Date().timeIntervalSince(freeStarted)).rounded(.up))
        if remaining <= 0 {
            finishFreeRecording()
            return
        }
        status = "Vrije opname: nog \(remaining) s. Gebruik je Mac zoals je altijd doet."
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.tick() }
    }

    func finishFreeRecording() {
        guard let recorder = freeRecorder else { return }
        recorder.stop()
        freeRecorder = nil
        isRecording = false
        let seconds = Int(Date().timeIntervalSince(freeStarted))
        let samples = recorder.samples
        let events = recorder.inputEvents
        analyse(source: "Vrije opname (\(seconds) s)") {
            let trials = MovementSegmenter.trials(from: samples)
            return (trials, InputHabits.learn(events: events, movements: trials.count))
        }
    }

    /// Analyses one or more files together: recordings exported from the app (.json) and
    /// CSVs from `humanmouse record`.
    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let source = urls.count == 1 ? "Bestand \(urls[0].lastPathComponent)" : "\(urls.count) bestanden samen"
        analyse(source: source) {
            var trials: [Trial] = []
            var habits: InputHabits?
            for url in urls {
                if url.pathExtension.lowercased() == "json" {
                    let recording = try? TrialRecording.load(from: url)
                    trials += recording?.trials ?? []
                    habits = InputHabits.merge(habits, recording?.habits)
                } else {
                    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    trials += MovementSegmenter.trials(from: TrajectoryCSV.decode(text))
                }
            }
            return (trials, habits)
        }
    }

    private func analyse(source: String, trials makeTrials: @escaping () -> ([Trial], InputHabits?)) {
        isAnalysing = true
        status = "Analyseren…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (trials, habits) = makeTrials()
            let result = Result { () -> FitReport in
                var report = try ProfileFitter.fit(trials)
                habits?.apply(to: &report.profile)
                return report
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isAnalysing = false
                switch result {
                case .success(let report):
                    self.setReport(report, source: source, trials: trials, habits: habits)
                case .failure(let error):
                    if case let FitError.notEnoughData(usable, needed) = error {
                        self.status = "Te weinig bruikbare bewegingen (\(usable), minimaal \(needed)). Neem langer op en beweeg tussen verschillende punten."
                    } else {
                        self.status = "Analyse mislukt: \(error)"
                    }
                }
            }
        }
    }

    func setReport(_ report: FitReport, source: String, trials: [Trial], habits: InputHabits? = nil, saved: Bool = false) {
        self.report = report
        reportSource = source
        lastTrials = trials
        lastHabits = habits
        lastIsSaved = saved
        status = "Analyse klaar: \(report.measured.trials) bewegingen"
        section = .analyse
    }

    /// Adds the analysed movements to the saved ones and learns the profile again on all
    /// of them together, so several calibration rounds make one profile.
    func savePersonal() {
        guard report != nil, !isAnalysing else { return }
        let newTrials = lastTrials
        let newHabits = lastIsSaved ? nil : lastHabits
        let fallback = report
        isAnalysing = true
        status = "Samenvoegen met je opgeslagen bewegingen en opnieuw leren…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () -> (FitReport, TrialRecording) in
                let recording = try ProfileStore.addToPersonalRecording(newTrials, habits: newHabits,
                                                                        source: "Alle opgeslagen bewegingen")
                var report = (try? ProfileFitter.fit(recording.trials)) ?? fallback!
                recording.habits?.apply(to: &report.profile)
                try ProfileStore.savePersonal(report.profile)
                return (report, recording)
            }
            let library = ProfileStore.loadPersonalLibrary()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isAnalysing = false
                switch result {
                case let .success((report, recording)):
                    let all = recording.trials
                    self.personal = report.profile
                    self.personalLibrary = library
                    self.savedMovementCount = all.count
                    self.setReport(report, source: "Mijn profiel: \(all.count) opgeslagen bewegingen samen", trials: all,
                                   habits: recording.habits, saved: true)
                    self.choice = .mine
                    self.status = "Opgeslagen. Mijn profiel is opnieuw geleerd op al je \(all.count) opgeslagen bewegingen."
                    self.regeneratePreview()
                case let .failure(error):
                    self.status = "Opslaan mislukt: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Forgets Mijn profiel and all saved movements, to start over.
    func clearPersonal() {
        try? FileManager.default.removeItem(at: ProfileStore.personalRecordingURL)
        try? FileManager.default.removeItem(at: ProfileStore.personalProfileURL)
        personal = nil
        personalLibrary = nil
        savedMovementCount = 0
        if choice == .mine { choice = .standard }
        status = "Mijn profiel en de opgeslagen bewegingen zijn gewist"
        regeneratePreview()
    }

    func exportRecording(to url: URL) {
        guard !lastTrials.isEmpty else { return }
        do {
            try TrialRecording(source: reportSource, trials: lastTrials, habits: lastHabits).save(to: url)
            status = "Opname (\(lastTrials.count) bewegingen) geëxporteerd naar \(url.lastPathComponent)"
        } catch {
            status = "Exporteren mislukt: \(error.localizedDescription)"
        }
    }

    func exportProfile(to url: URL) {
        guard let report = report else { return }
        do {
            try ProfileStore.save(report.profile, to: url)
            status = "Profiel geëxporteerd naar \(url.lastPathComponent)"
        } catch {
            status = "Exporteren mislukt: \(error.localizedDescription)"
        }
    }
}
