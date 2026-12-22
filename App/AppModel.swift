import AppKit
import CoreGraphics
import SwiftUI

enum SidebarSection: Hashable {
    case move, calibrate, analyse, blindTest
}

enum SettingsTab: Hashable {
    case general, mouseAndScreen, updates, advanced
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

/// Which preview request is the newest, shared with the preview queue.
final class PreviewTicket {
    private let lock = NSLock()
    private var latest = 0

    /// A new request; earlier ones are now outdated.
    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        latest += 1
        return latest
    }

    func isLatest(_ ticket: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ticket == latest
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

/// The line that says what HumanMouse is doing. Apart from AppModel, because it changes with
/// every movement of a demo and every second of a recording: only the views that show it
/// refresh then, not the whole window.
final class StatusLine: ObservableObject {
    @Published var text = "Klaar"
}

/// The example movements on Bewegen, apart from AppModel for the same reason: dragging a
/// slider makes many of them a second.
final class PreviewModel: ObservableObject {
    @Published var lines: [[TrajectorySample]] = []
}

final class AppModel: ObservableObject {
    // Navigation
    @Published var section: SidebarSection? = .move

    // Profile settings, each remembered. Changing one redraws the preview, wherever it was
    // changed (also from the menu bar panel).
    // Until you pick one, your own profile is the default as soon as there is one.
    @Published var choice = ProfileChoice(rawValue: UserDefaults.standard.string(forKey: "choice") ?? "")
        ?? (FileManager.default.fileExists(atPath: ProfileStore.personalProfileURL.path) ? .mine : .standard) {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: "choice"); settingChanged(oldValue != choice) }
    }
    @Published var speed = AppModel.storedDouble("speed", 1.0) {
        didSet { UserDefaults.standard.set(speed, forKey: "speed"); settingChanged(oldValue != speed) }
    }
    @Published var targetWidth = AppModel.storedDouble("targetWidth", 24) {
        didSet { UserDefaults.standard.set(targetWidth, forKey: "targetWidth"); settingChanged(oldValue != targetWidth) }
    }
    @Published var useCustomRate = UserDefaults.standard.bool(forKey: "useCustomRate") {
        didSet { UserDefaults.standard.set(useCustomRate, forKey: "useCustomRate"); settingChanged(oldValue != useCustomRate) }
    }
    @Published var rate = AppModel.storedDouble("rate", 125) {
        didSet { UserDefaults.standard.set(rate, forKey: "rate"); settingChanged(oldValue != rate) }
    }
    @Published var leftHanded = UserDefaults.standard.bool(forKey: "leftHanded") {
        didSet { UserDefaults.standard.set(leftHanded, forKey: "leftHanded"); settingChanged(oldValue != leftHanded) }
    }

    /// A remembered number, or `fallback` when it was never set.
    private static func storedDouble(_ key: String, _ fallback: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? fallback
    }

    private func settingChanged(_ changed: Bool) {
        if changed { regeneratePreview() }
    }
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
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: "keepAwake")
            updateActivity()
        }
    }
    /// Do not start moving while another app keeps the screen on, as a playing video does.
    @Published var pauseDuringVideo = UserDefaults.standard.bool(forKey: "pauseDuringVideo") {
        didSet { UserDefaults.standard.set(pauseDuringVideo, forKey: "pauseDuringVideo") }
    }
    /// Idle long enough to start, but waiting for a video to end.
    @Published private(set) var isHeldByVideo = false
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
    @Published var guardEnabled = UserDefaults.standard.object(forKey: "guardEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(guardEnabled, forKey: "guardEnabled") }
    }
    @Published var demoCount = UserDefaults.standard.object(forKey: "demoCount") as? Int ?? 8 {
        didSet { UserDefaults.standard.set(demoCount, forKey: "demoCount") }
    }
    @Published var moveX = AppModel.storedDouble("moveX", 800) {
        didSet { UserDefaults.standard.set(moveX, forKey: "moveX") }
    }
    @Published var moveY = AppModel.storedDouble("moveY", 450) {
        didSet { UserDefaults.standard.set(moveY, forKey: "moveY") }
    }
    /// The 3-second countdown of "Aanwijzen" is running.
    @Published private(set) var isCapturingPosition = false

    // State
    @Published private(set) var personal: HumanProfile? = ProfileStore.loadPersonal()
    /// The movements Mijn profiel is made of (training folder plus saved in the app), read once
    /// (in the background at launch) and kept here, so
    /// calibration and Echt of nep do not read the file again each time.
    @Published private(set) var savedTrials: [Trial] = []
    /// The library built from them; profile "mine" builds its movements from it.
    @Published private(set) var personalLibrary: MotionLibrary?
    /// The saved movements have been read (or there are none).
    @Published private(set) var savedMovementsLoaded = false
    /// The files in the training folder, and how many movements did not fit in the limit.
    @Published private(set) var trainingFiles: [TrainingData.File] = []
    @Published private(set) var trainingLeftOut = 0
    /// How many movements were saved from the app itself: what "Begin opnieuw…" would erase.
    @Published private(set) var savedInAppCount = 0
    private var isLoadingTraining = false
    /// How many movements are saved for Mijn profiel.
    var savedMovementCount: Int { savedTrials.count }
    @Published private(set) var isRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var isAnalysing = false
    let statusLine = StatusLine()
    /// Shorthand for the status line. Views that show it observe `statusLine` instead.
    var status: String {
        get { statusLine.text }
        set { statusLine.text = newValue }
    }
    @Published private(set) var trusted = MacMouseDriver.isTrusted(prompt: false)
    private let scrollReverser = ScrollReverser()
    /// Flip the external mouse wheel to traditional scrolling while the trackpad keeps macOS's
    /// "natural" direction. A standalone utility, independent of the motion engine.
    @Published var reverseMouseScroll = UserDefaults.standard.bool(forKey: "reverseMouseScroll") {
        didSet {
            UserDefaults.standard.set(reverseMouseScroll, forKey: "reverseMouseScroll")
            applyScrollReverser(prompt: true)
        }
    }
    /// Dims the screen below the hardware minimum (for night use).
    let screenDimmer = ScreenDimmer()
    let preview = PreviewModel()
    @Published private(set) var report: FitReport?
    @Published private(set) var reportSource = ""
    /// The movements behind the current report, for "Exporteer opname…".
    @Published private(set) var lastTrials: [Trial] = []
    /// Click and scroll counts belonging to the last analysis, if it had any.
    @Published private(set) var lastHabits: InputHabits?
    /// Whether lastTrials/lastHabits are the saved movements themselves (saving them again
    /// would add nothing).
    @Published private(set) var lastIsSaved = false
    @Published var freeSeconds: Double = 60

    // Mens-vs-bot vergelijking (experimenteel)
    enum ComparePhase: Equatable {
        case idle, recordingSelf, waitBeforeBot, recordingBot, analysing, done, failed(String)
    }
    @Published var compareEnabled = UserDefaults.standard.bool(forKey: "compareEnabled") {
        didSet { UserDefaults.standard.set(compareEnabled, forKey: "compareEnabled") }
    }
    @Published var compareMinutes: Double = {
        let v = UserDefaults.standard.double(forKey: "compareMinutes"); return v > 0 ? v : 1
    }() {
        didSet { UserDefaults.standard.set(compareMinutes, forKey: "compareMinutes") }
    }
    /// Reuse the last recorded human reference instead of recording a fresh one, so every bot
    /// run is compared against the *same* movements — otherwise the baseline shifts each run and
    /// you cannot tell a real improvement from recording-to-recording noise.
    @Published var compareReuseReference = UserDefaults.standard.bool(forKey: "compareReuseReference") {
        didSet { UserDefaults.standard.set(compareReuseReference, forKey: "compareReuseReference") }
    }
    /// Whether a saved human reference recording (with enough movements) exists to reuse.
    /// Kept up to date by refreshCompareReference(): finding out means reading the whole
    /// recording from disk, which must never happen while drawing.
    @Published private(set) var compareReferenceAvailable = false
    @Published private(set) var comparePhase: ComparePhase = .idle
    /// A comparison is in progress (not idle, finished or failed).
    var compareIsRunning: Bool {
        switch comparePhase {
        case .recordingSelf, .waitBeforeBot, .recordingBot, .analysing: return true
        case .idle, .done, .failed: return false
        }
    }
    @Published private(set) var compareStatus = ""
    @Published private(set) var compareResult: String?
    @Published private(set) var compareFiles: (human: URL, bot: URL)?
    private var compareHumanURL: URL?
    /// The movements you just made, so the bot can repeat the same distances and target
    /// sizes — a fair test, where only the motion itself can differ, not the task.
    private var compareHumanTrials: [Trial] = []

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
    /// Work that moves the mouse, so quitting can wait until it has let go of the buttons.
    private let playback = DispatchGroup()
    private var isStartingIdle = false
    private var idleTimer: Timer?
    private var activityToken: NSObjectProtocol?
    private var activityIsPrecise = false
    private var awakeToken: NSObjectProtocol?
    private var statusBar: StatusBarController?
    private var hotKey: HotKey?
    private var dimHotKey: HotKey?
    /// Updates the app from the folder it was built from.
    let updater = Updater()
    /// Whether the system-wide shortcut could be registered (another app may own it).
    @Published private(set) var hotKeyAvailable = false
    @Published private(set) var dimHotKeyAvailable = false
    /// The tab of the settings window that is in front.
    @Published var settingsTab = SettingsTab.general
    private var mainWindow: NSWindow?

    init() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: Notification.Name("com.apple.screensaver.didstart"), object: nil, queue: .main) { _ in
            ScreenWatch.shared.screensaverRunning = true
        }
        center.addObserver(forName: Notification.Name("com.apple.screensaver.didstop"), object: nil, queue: .main) { _ in
            ScreenWatch.shared.screensaverRunning = false
        }
        // Sent when the Accessibility permission of any app changes; it takes effect just after.
        center.addObserver(forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.refreshTrust() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.finishPlayback()
        }
        // The Dock icon comes and goes with the windows.
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeMainNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.updateDockIcon() }
            }
        }
        updateIdleWatcher()
        loadSavedMovements()
        refreshCompareReference()
        // Keep the login item pointing at this copy of the app, wherever it is now.
        if startAtLogin { try? LoginItem.write() }
    }
    private var freeRecorder: MouseRecorder?
    private var freeStarted = Date()
    private var compareRecorder: MouseRecorder?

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
        // Stable per-session motor program for all generated motion: repeated aims in the same
        // direction trace a consistent path, as a real hand does, instead of scattering far
        // more than a person (the self-similarity tell). The presets and the fitter keep their
        // own defaults, so this is the app's choice, applied here at the single point of use.
        if p.motorConsistency == 0 { p.motorConsistency = 0.7 }
        // Stop fussing like a person does: settle once the cursor is inside the target instead of
        // micro-centring it. The fitter leaves these untouched, so they carry into a fitted
        // profile too. This cuts the over-correcting that made the bot slower, longer and less
        // prone to overshoot than you. Precise work keeps its own careful tolerance.
        if choice != .precise {
            if p.targetTolerance < 0.42 { p.targetTolerance = 0.42 }
            if p.maxCorrections > 3 { p.maxCorrections = 3 }
        }
        return p
    }

    /// The recorded movements to generate from: only for "Mijn profiel".
    var effectiveLibrary: MotionLibrary? {
        choice == .mine ? personalLibrary : nil
    }

    // MARK: Permission

    func refreshTrust(prompt: Bool = false) {
        let now = MacMouseDriver.isTrusted(prompt: prompt)
        // Publishing redraws every view, so only do it when something changed.
        if now != trusted { trusted = now }
        // Permission is often granted after launch (every ad-hoc build loses it): start the
        // reverser then too, or the switch would read "on" while nothing is reversed.
        if !trusted {
            scrollReverser.stop()
        } else if reverseMouseScroll, !scrollReverser.isRunning {
            startScrollReverser()
        }
    }

    /// Starts or stops the scroll-wheel reverser to match the setting. Intercepting events needs
    /// Accessibility permission, so when turning it on we check (and optionally prompt for) trust.
    func applyScrollReverser(prompt: Bool) {
        guard reverseMouseScroll else { scrollReverser.stop(); return }
        refreshTrust(prompt: prompt)  // starts the reverser when permission is there
        if !trusted { status = "Scroll omkeren heeft Toegankelijkheid nodig." }
    }

    private func startScrollReverser() {
        if scrollReverser.start() {
            status = "Extern muiswiel wordt omgekeerd."
        } else {
            status = "Scroll omkeren kon niet starten — geef Toegankelijkheid en zet opnieuw aan."
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Saved movements

    /// The folder as it was when Mijn profiel was last learned from it.
    private static let learnedFolderKey = "learnedTrainingFolder"

    /// Reads the training folder and the saved movements in the background (together they can
    /// be many MB) and builds the library from them. The profile is learned again only when
    /// the folder changed or the learned profile is missing; otherwise the saved one is used.
    private func loadSavedMovements() {
        guard !isLoadingTraining else { return }
        isLoadingTraining = true
        let missing = personal == nil
        let learned = UserDefaults.standard.string(forKey: AppModel.learnedFolderKey) ?? ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            try? FileManager.default.createDirectory(at: TrainingData.folderURL, withIntermediateDirectories: true)
            let folder = TrainingData.fingerprint()
            let data = TrainingData.collect()
            let library = MotionLibrary(trials: data.trials)
            let relearned: HumanProfile? = {
                guard missing || folder != learned,
                      var profile = try? ProfileFitter.fit(data.trials).profile else { return nil }
                data.habits?.apply(to: &profile)
                try? ProfileStore.savePersonal(profile)
                return profile
            }()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isLoadingTraining = false
                // An analysis of the profile as it was before is out of date now.
                if self.lastIsSaved, folder != learned || data.trials.count != self.savedTrials.count { self.forgetReport() }
                self.savedTrials = data.trials
                self.trainingFiles = data.files
                self.trainingLeftOut = data.leftOut
                self.savedInAppCount = data.savedCount
                self.personalLibrary = library.isUsable ? library : nil
                self.savedMovementsLoaded = true
                UserDefaults.standard.set(folder, forKey: AppModel.learnedFolderKey)
                if let profile = relearned {
                    self.personal = profile
                    // Never chose a profile yourself: then your own is the default.
                    if UserDefaults.standard.string(forKey: "choice") == nil { self.choice = .mine }
                    if folder != learned {
                        self.status = "Mijn profiel is geleerd uit \(data.trials.count) bewegingen"
                    }
                }
                if folder != learned, data.trials.isEmpty, !data.savedUnreadable {
                    // The folder was emptied and nothing else is saved: the profile learned
                    // from those files goes too, and the app is as it was without them.
                    try? FileManager.default.removeItem(at: ProfileStore.personalProfileURL)
                    self.personal = nil
                    if self.choice == .mine { self.choice = .standard }
                }
                if data.savedUnreadable {
                    self.status = "Je opgeslagen bewegingen konden niet gelezen worden. Er is niets overschreven: \(ProfileStore.personalRecordingURL.path)"
                }
                if self.choice == .mine { self.regeneratePreview() }
            }
        }
    }

    /// Picks up files that were added to or removed from the training folder meanwhile.
    func refreshTraining() {
        guard savedMovementsLoaded, !isLoadingTraining, !isAnalysing, !isRunning else { return }
        let learned = UserDefaults.standard.string(forKey: AppModel.learnedFolderKey) ?? ""
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard TrainingData.fingerprint() != learned else { return }
            DispatchQueue.main.async { self?.loadSavedMovements() }
        }
    }

    func openTrainingFolder() {
        let folder = TrainingData.folderURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    // MARK: Preview

    private let previewQueue = DispatchQueue(label: "humanmouse.preview", qos: .userInitiated)
    private let latestPreview = PreviewTicket()

    /// Draws five example movements in the background. Dragging a slider asks for many
    /// previews a second: the queue runs one at a time and skips any request that a newer
    /// one has already replaced, so the window never stutters and the last setting wins.
    func regeneratePreview() {
        let ticket = latestPreview.next()
        let profile = effectiveProfile
        let library = effectiveLibrary
        let spread = moveTempoSpread
        let varies = slowVariation
        let drift = variationSettings
        let width = targetWidth
        let ticketBox = latestPreview
        previewQueue.async { [weak self] in
            guard ticketBox.isLatest(ticket) else { return }
            let session = MotionSession(profile: profile, library: library)
            session.moveTempoSD = spread
            let origin = AppModel.previewOrigin
            let target = AppModel.previewTarget
            let lines = (0..<5).map { _ -> [TrajectorySample] in
                // Each line at its own moment of the slow drift, so the sliders show their effect.
                if varies { session.enableSlowVariation(drift) }
                return [TrajectorySample(t: 0, position: origin)] + session.move(from: origin, to: target, targetWidth: width)
            }
            DispatchQueue.main.async {
                guard ticketBox.isLatest(ticket) else { return }
                self?.preview.lines = lines
            }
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

    /// Before quitting (also to install an update): stop moving and wait, briefly, until a held
    /// mouse button has been released.
    private func finishPlayback() {
        stopFlag.value = true
        _ = playback.wait(timeout: .now() + 0.5)
    }

    /// Lets the user point at a spot: after 3 seconds the cursor position is taken.
    func capturePosition() {
        guard !isCapturingPosition else { return }
        isCapturingPosition = true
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
            self.isCapturingPosition = false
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
        let playback = self.playback
        playback.enter()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            defer { playback.leave() }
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
                message = "Fout: \(AppModel.describe(error))"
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
            isHeldByVideo = false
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
        // Precise timing costs battery and is only useful while the mouse is moving.
        if let token = activityToken, !needed || activityIsPrecise != isRunning {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        if needed && activityToken == nil {
            activityIsPrecise = isRunning
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: isRunning ? [.userInitiatedAllowingIdleSystemSleep, .latencyCritical]
                                   : .userInitiatedAllowingIdleSystemSleep,
                reason: isRunning ? "HumanMouse: bewegingen precies op tijd afspelen" : "HumanMouse: inactiviteit bewaken")
        }
        // From the moment automatic movement is on, not only while moving: the screen saver
        // could otherwise start during the waiting time.
        let awake = idleEnabled && keepAwake
        if awake && awakeToken == nil {
            awakeToken = ScreenWatch.keepAwake()
        } else if !awake, let token = awakeToken {
            ScreenWatch.allowRest(token)
            awakeToken = nil
        }
    }

    /// Nothing else is using the mouse or needs it left alone.
    private var canStartIdle: Bool {
        // A finished or failed comparison must not block idle mode: only a running one does.
        idleEnabled && !isRunning && !isRecording && !isCalibrating() && !compareIsRunning
            // Never behind a locked screen; and, unless asked to keep it awake, not on a resting one.
            && !ScreenWatch.shared.screenLocked() && (keepAwake || !ScreenWatch.shared.screenResting())
            && UserActivity.secondsIdle() >= idleMinutes * 60
    }

    private func checkIdle() {
        if let rested = restedAt {
            // Stopped to let the screen sleep: only start again after the user was back.
            if UserActivity.secondsIdle() < Date().timeIntervalSince(rested) { restedAt = nil }
            return
        }
        let ready = canStartIdle
        let held = ready && pauseDuringVideo && ScreenWatch.otherAppKeepsDisplayOn()
        if held != isHeldByVideo { isHeldByVideo = held }
        guard ready, !held, !isStartingIdle else { return }
        refreshTrust()
        guard trusted else { return }
        if keepAwake {
            startIdle(restTimeout: nil)
            return
        }
        // Asking macOS when the screen would rest runs two small programs: not on the main thread.
        isStartingIdle = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let timeout = ScreenWatch.restTimeout()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isStartingIdle = false
                if self.canStartIdle { self.startIdle(restTimeout: timeout) }
            }
        }
    }

    private func startIdle(restTimeout: Double?) {
        let minutes = Int(idleMinutes)
        let options = wanderOptions
        let widths = wanderWidths
        // Our own movement counts as activity for macOS, so the screen would never sleep.
        // Unless asked to keep it awake, stop when macOS would have let it rest.
        var deadline: Date? = nil
        if let timeout = restTimeout {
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
            hotKey = HotKey(.idle) { [weak self] in self?.toggleIdleFromShortcut() }
            hotKeyAvailable = hotKey != nil
        }
        if dimHotKey == nil {
            // Without a sound, unlike the other one: this is for when someone is asleep.
            dimHotKey = HotKey(.dim) { [weak self] in self?.screenDimmer.enabled.toggle() }
            dimHotKeyAvailable = dimHotKey != nil
        }
        // Resume the scroll reverser if it was left on, without prompting on launch.
        applyScrollReverser(prompt: false)
        // Restore the screen dim if it was left on.
        screenDimmer.apply()
    }

    /// What is switched on and really working, in a few words, for the menu bar.
    var activeFeatures: [String] {
        var active: [String] = []
        if idleEnabled {
            active.append(isHeldByVideo ? "wacht tot de video stopt" : "beweegt na \(Int(idleMinutes)) min inactiviteit")
        }
        if reverseMouseScroll && trusted { active.append("muiswiel omgekeerd") }
        if screenDimmer.enabled { active.append("scherm gedimd") }
        return active
    }

    /// ⌃⌥⌘I: automatic movement on or off, with a sound, since the window is often hidden.
    func toggleIdleFromShortcut() {
        // Turning it off stops automatic movement (updateIdleWatcher), not a demo you started.
        idleEnabled.toggle()
        NSSound(named: idleEnabled ? "Tink" : "Pop")?.play()
        status = idleEnabled ? "Automatisch bewegen staat aan (\(HotKey.Key.idle.display))" : "Automatisch bewegen staat uit (\(HotKey.Key.idle.display))"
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
            DispatchQueue.main.async {
                window.orderOut(nil)
                self.updateDockIcon()
            }
        }
    }

    /// In the Dock only while a window is open; without one the app lives in the menu bar.
    private func updateDockIcon() {
        guard !NSApp.isHidden else { return }  // hidden windows are still open
        let hasWindow = NSApp.windows.contains {
            ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.titled) && $0.canBecomeMain
        }
        setInDock(hasWindow)
    }

    private func setInDock(_ inDock: Bool) {
        let policy: NSApplication.ActivationPolicy = inDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if inDock { applyAppIcon() }
    }

    /// Shows a window from the menu bar. macOS needs a moment after the app gets its Dock icon
    /// back before it lets a window come to the front.
    private func bringForward(_ show: @escaping () -> Void) {
        setInDock(true)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            show()
        }
    }

    /// HumanMouse › Instellingen…, also from the menu bar panel.
    func openSettings() {
        bringForward {
            if #available(macOS 13, *) {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } else {
                NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            }
        }
    }

    func showMainWindow() {
        bringForward { [weak self] in
            if let window = self?.mainWindow {
                window.makeKeyAndOrderFront(nil)
            } else {
                NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
            }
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
            return (trials, InputHabits.learn(events: events, movements: trials.count), [])
        }
    }

    // MARK: Mens-vs-bot vergelijking

    /// Streamlined benchmark: record yourself for a while, then let the bot move for the
    /// same time, then run scripts/detect_tells.py on both and show the result.
    func startComparison() {
        switch comparePhase {
        case .idle, .done, .failed: break
        default: return  // already running
        }
        guard !isRunning, !isRecording, !isCalibrating() else {
            compareStatus = "Stop eerst wat er nu loopt."
            return
        }
        refreshTrust(prompt: true)
        guard trusted else {
            comparePhase = .failed("Geen toestemming: de bot mag de muis pas bewegen als je HumanMouse aanzet onder Toegankelijkheid.")
            return
        }
        compareResult = nil
        compareFiles = nil
        compareHumanURL = nil
        let seconds = max(10, compareMinutes * 60)

        // Reuse a saved reference: skip recording and let the bot replay the same movements as
        // last time, so a changed result reflects the bot, not a new (and different) recording.
        if compareReuseReference, let url = AppModel.savedReferenceURL(),
           let trials = AppModel.savedReferenceTrials(), trials.count >= 5 {
            compareHumanURL = url
            compareHumanTrials = trials
            compareStatus = "Opgeslagen opname hergebruikt (\(trials.count) bewegingen)."
            startBotPhase(seconds: seconds)
            return
        }

        // Phase 1: record the user.
        comparePhase = .recordingSelf
        let recorder = MouseRecorder(recordsInput: true)
        recorder.begin()
        compareRecorder = recorder
        countdown(seconds, phase: .recordingSelf,
                  label: { "Opname 1 van 2 — beweeg zelf zoals altijd. Nog \($0) s." }) { [weak self] in
            self?.finishSelfPhase(seconds: seconds)
        }
    }

    func cancelComparison() {
        compareRecorder?.stop()
        compareRecorder = nil
        if isRunning { stopFlag.value = true }
        // Make sure the mouse is never left locked, whatever phase we cancel from.
        _ = CGAssociateMouseAndMouseCursorPosition(1)
        comparePhase = .idle
        compareStatus = "Vergelijking afgebroken."
    }

    private func finishSelfPhase(seconds: Double) {
        guard comparePhase == .recordingSelf, let recorder = compareRecorder else { return }
        recorder.stop()
        compareRecorder = nil
        let samples = recorder.samples
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let trials = MovementSegmenter.trials(from: samples)
            let url = AppModel.compareFileURL("mens")
            try? TrialRecording(source: "Jij (\(Int(seconds)) s)", trials: trials).save(to: url)
            DispatchQueue.main.async {
                guard let self = self, self.comparePhase == .recordingSelf else { return }
                self.compareHumanURL = url
                self.refreshCompareReference()
                if trials.count < 5 {
                    self.comparePhase = .failed("Te weinig eigen bewegingen opgenomen (\(trials.count)). Beweeg de hele tijd door en probeer het opnieuw.")
                    return
                }
                self.compareHumanTrials = trials
                self.startBotPhase(seconds: seconds)
            }
        }
    }

    /// Explains what happens next, then a short pause so you can take your hand off the mouse
    /// before the bot takes over and the mouse is locked.
    private func startBotPhase(seconds: Double) {
        comparePhase = .waitBeforeBot
        let alert = NSAlert()
        alert.messageText = "De botmuis gaat zo bewegen"
        alert.informativeText = """
            Haal je hand van de muis en het trackpad. Zodra je op ‘Begin’ klikt, telt de app 3 seconden af en neemt de bot de muis over.

            Tijdens de opname is de muis vergrendeld, zodat je de bot niet per ongeluk kunt storen. Druk op Esc (of een andere toets) om te stoppen.
            """
        alert.addButton(withTitle: "Begin")
        alert.addButton(withTitle: "Annuleer")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            cancelComparison()
            return
        }
        guard comparePhase == .waitBeforeBot else { return }
        countdown(3, phase: .waitBeforeBot,
                  label: { "Laat de muis los — de bot begint over \($0) s." }) { [weak self] in
            self?.runBotPhase(seconds: seconds)
        }
    }

    private func runBotPhase(seconds: Double) {
        guard comparePhase == .waitBeforeBot else { return }
        comparePhase = .recordingBot
        isRunning = true
        idleActive = true
        updateActivity()
        stopFlag.value = false

        // The bot repeats the movements you just made (same displacement and target size
        // for each), so the two recordings only differ in the motion itself — not in how far
        // or to what size of target you happened to move. A safety cap keeps a stuck run from
        // going on forever; the real length follows your own moves.
        let trials = compareHumanTrials
        // Fit the bot to the movements you just recorded — the speed-profile shape (where the
        // speed peaks and how peaked it is), the report timing, the aim error and the curve —
        // so it imitates you instead of a generic preset. effectiveProfile already carries the
        // stable motor program; the fit keeps it. The fit itself runs on the background queue
        // below (it is not instant), with a plain timing match as fallback for short recordings.
        let fitBase = effectiveProfile
        let library = effectiveLibrary
        let varies = slowVariation
        let drift = variationSettings
        let moveSpread = moveTempoSpread
        let flag = stopFlag
        let deadline = Date().addingTimeInterval(max(120, seconds * 4 + 30))
        let total = trials.count
        let playback = self.playback
        playback.enter()

        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            defer { playback.leave() }
            // Any key pressed from here on means: stop and give me the mouse.
            let loopStart = Date()
            let stopRequested = {
                flag.value || Date() >= deadline || ScreenWatch.shared.screenLocked()
                    || UserActivity.secondsSinceKeyboard() < Date().timeIntervalSince(loopStart)
            }

            // Fit to your recorded movements so the bot's speed-profile shape, timing, aim and
            // curve match yours; keep the stable motor program from the base profile. If there
            // are too few trials to fit, fall back to matching just the report timing by hand
            // (median sample gap → sample interval, its spread → jitter), which keeps position
            // and time consistent and removes the plain Hz / too-even-clock difference.
            // This takes a while, so it runs BEFORE the mouse is locked: you keep your mouse
            // while the bot is being prepared.
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.comparePhase == .recordingBot else { return }
                self.compareStatus = "Opname 2 van 2 — profiel afstemmen op je bewegingen… (je muis is nog vrij)"
            }
            var profile = fitBase
            if let report = try? ProfileFitter.fit(trials, base: fitBase) {
                profile = report.profile
                profile.motorConsistency = fitBase.motorConsistency
            } else {
                let humanDts = trials.flatMap { trial in
                    zip(trial.samples, trial.samples.dropFirst()).map { $0.1.t - $0.0.t }
                }.filter { $0 > 0 }.sorted()
                if !humanDts.isEmpty {
                    let medianDt = humanDts[humanDts.count / 2]
                    if medianDt > 0 { profile.pollingRate = min(1000, max(30, 1 / medianDt)) }
                    let mean = humanDts.reduce(0, +) / Double(humanDts.count)
                    let variance = humanDts.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(humanDts.count)
                    profile.pollingJitter = min(variance.squareRoot(), medianDt * 0.8)
                }
            }

            // Lock the mouse: moving the physical mouse or trackpad no longer moves the
            // cursor, so you cannot disturb the bot. The bot still drives the cursor through
            // posted events. Always re-enabled afterwards — even on error — so the mouse is
            // never left stuck; a key press (below) is the way out. Not locked at all when
            // the comparison was stopped while the profile was being fitted.
            let stoppedBeforeStart = stopRequested()
            if !stoppedBeforeStart { _ = CGAssociateMouseAndMouseCursorPosition(0) }
            defer { if !stoppedBeforeStart { _ = CGAssociateMouseAndMouseCursorPosition(1) } }

            let driver = MacMouseDriver()
            // The mouse is locked, so the "did the user grab the mouse" guard is both
            // unnecessary and wrong (it would fire on the bot's own movement). Off instead,
            // with a keyboard escape hatch.
            driver.guardEnabled = false
            // The mouse is locked, so place the cursor explicitly (a posted event alone may
            // not move it while disassociated).
            driver.forceWarp = true
            driver.shouldStop = stopRequested
            let session = MotionSession(profile: profile, library: library)
            if varies { session.enableSlowVariation(drift) }
            session.moveTempoSD = moveSpread
            driver.syncCursor()
            driver.startCapture()
            var interrupted: String?
            var done = 0
            do {
                for (i, trial) in trials.enumerated() {
                    if driver.shouldStop?() == true { throw DriverError.cancelled }
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.comparePhase == .recordingBot else { return }
                        self.compareStatus = "Opname 2 van 2 — de bot herhaalt je bewegingen (\(i + 1)/\(total)). Muis vergrendeld; Esc om te stoppen."
                    }
                    // Reproduce your exact screen positions. Put the cursor where this move
                    // started (a silent warp, not recorded), pause so the recording has a real
                    // time gap there, then play the move to the exact point you reached. Using
                    // your real coordinates — not an offset from wherever the bot happens to be
                    // — means the bot never drifts into a screen edge and clips the movement.
                    _ = CGWarpMouseCursorPosition(CGPoint(x: trial.start.x, y: trial.start.y))
                    driver.syncCursor()
                    // The still pause is what splits the capture back into one trial per move
                    // (MovementSegmenter cuts on silence), and it mirrors the pauses between
                    // your own movements.
                    Thread.sleep(forTimeInterval: session.uniform(0.3...0.6))
                    try driver.play(session.move(from: trial.start, to: trial.target, targetWidth: trial.width))
                    done = i + 1
                }
            } catch DriverError.cancelled {
                if done < total { interrupted = "gestopt" }
            } catch {
                interrupted = "\(error)"
            }
            let samples = driver.finishCapture()
            driver.releaseHeldButton()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isRunning = false
                self.idleActive = false
                self.updateActivity()
                self.finishBotPhase(samples: samples, seconds: seconds, interrupted: interrupted)
            }
        }
    }

    private func finishBotPhase(samples: [TrajectorySample], seconds: Double, interrupted: String?) {
        guard comparePhase == .recordingBot else { return }
        guard let human = compareHumanURL else { comparePhase = .idle; return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let trials = MovementSegmenter.trials(from: samples)
            let bot = AppModel.compareFileURL("bot")
            try? TrialRecording(source: "HumanMouse (je bewegingen nagespeeld)", trials: trials).save(to: bot)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if trials.count < 5 {
                    let why = interrupted.map { ": \($0)" } ?? ""
                    self.comparePhase = .failed("Te weinig botbewegingen opgenomen (\(trials.count))\(why).")
                    return
                }
                self.runComparisonAnalysis(human: human, bot: bot)
            }
        }
    }

    private func runComparisonAnalysis(human: URL, bot: URL) {
        comparePhase = .analysing
        compareStatus = "Analyseren met detect_tells.py…"
        compareFiles = (human, bot)
        guard let script = AppModel.detectScriptURL() else {
            compareResult = "detect_tells.py niet gevonden. De opnames staan hier:\n\(human.path)\n\(bot.path)\n\n"
                + "Draai de analyse zelf vanuit de humanmouse-map:\npython3 scripts/detect_tells.py --human \"\(human.path)\" --bot \"\(bot.path)\""
            comparePhase = .done
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let cmd = "python3 \(AppModel.shellQuote(script.path)) --human \(AppModel.shellQuote(human.path)) --bot \(AppModel.shellQuote(bot.path))"
            let (code, out) = AppModel.loginShell(cmd)
            DispatchQueue.main.async {
                guard let self = self else { return }
                let notFound = code == 127 || out.lowercased().contains("command not found") || out.contains("No such file")
                if code == 0, !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.compareResult = out
                } else if notFound {
                    self.compareResult = "python3 is niet gevonden op dit systeem, dus de analyse kon niet draaien.\n"
                        + "De opnames zijn bewaard:\n\(human.path)\n\(bot.path)"
                } else {
                    self.compareResult = out.isEmpty ? "De analyse gaf geen uitvoer." : out
                }
                self.comparePhase = .done
                self.compareStatus = "Vergelijking klaar."
            }
        }
    }

    // MARK: Comparison helpers

    private func countdown(_ seconds: Double, phase: ComparePhase, label: @escaping (Int) -> String,
                           onFinish: @escaping () -> Void) {
        let start = Date()
        func tick() {
            guard self.comparePhase == phase else { return }  // cancelled or moved on
            let remaining = Int((seconds - Date().timeIntervalSince(start)).rounded(.up))
            if remaining <= 0 { onFinish(); return }
            self.compareStatus = label(remaining)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tick() }
        }
        tick()
    }

    static func compareDirectory() -> URL {
        let dir = ProfileStore.personalRecordingURL.deletingLastPathComponent().appendingPathComponent("vergelijking")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func compareFileURL(_ kind: String) -> URL {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        return compareDirectory().appendingPathComponent("\(f.string(from: Date()))-\(kind).json")
    }

    /// The most recent saved human reference recording ("…-mens.json"), used when you choose to
    /// reuse it so every bot run is measured against the same movements. The files are
    /// timestamped, so the newest one is the latest reference.
    static func savedReferenceURL() -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: compareDirectory(), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasSuffix("-mens.json") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }.first
    }

    private func refreshCompareReference() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let available = (AppModel.savedReferenceTrials()?.count ?? 0) >= 5
            DispatchQueue.main.async { self?.compareReferenceAvailable = available }
        }
    }

    static func savedReferenceTrials() -> [Trial]? {
        guard let url = savedReferenceURL(),
              let recording = try? TrialRecording.load(from: url) else { return nil }
        return recording.trials
    }

    /// The analysis script: bundled in the app, or in the source checkout it was built from.
    static func detectScriptURL() -> URL? {
        if let u = Bundle.main.url(forResource: "detect_tells", withExtension: "py") { return u }
        if let dir = Bundle.main.infoDictionary?["HMSourceDirectory"] as? String {
            let u = URL(fileURLWithPath: dir).appendingPathComponent("scripts/detect_tells.py")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    private static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Runs a command in a login shell, so python3 is found on PATH as in Terminal.
    private static func loginShell(_ command: String) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-lc", command]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Analyses one or more files together: recordings exported from the app (.json) and
    /// CSVs from `humanmouse record`. Files that cannot be read are named in the status.
    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let source = urls.count == 1 ? "Bestand \(urls[0].lastPathComponent)" : "\(urls.count) bestanden samen"
        analyse(source: source) {
            var trials: [Trial] = []
            var habits: InputHabits?
            var unreadable: [String] = []
            for url in urls {
                if url.pathExtension.lowercased() == "json" {
                    guard let recording = try? TrialRecording.load(from: url) else {
                        unreadable.append(url.lastPathComponent)
                        continue
                    }
                    trials += recording.trials
                    habits = InputHabits.merge(habits, recording.habits)
                } else {
                    let samples = (try? String(contentsOf: url, encoding: .utf8)).map(TrajectoryCSV.decode) ?? []
                    guard !samples.isEmpty else {
                        unreadable.append(url.lastPathComponent)
                        continue
                    }
                    trials += MovementSegmenter.trials(from: samples)
                }
            }
            return (trials, habits, unreadable)
        }
    }

    /// Shows the analysis of everything in Mijn profiel, without importing anything again.
    func analyseSaved() {
        guard !isAnalysing, !savedTrials.isEmpty else { return }
        analyse(source: "Mijn profiel: \(savedTrials.count) bewegingen samen", saved: true) {
            let data = TrainingData.collect()
            return (data.trials, data.habits, [])
        }
    }

    /// Runs `makeTrials` and the fit in the background. `makeTrials` also returns the names
    /// of files it could not read, so the status can say so instead of only "too few".
    private func analyse(source: String, saved: Bool = false, trials makeTrials: @escaping () -> ([Trial], InputHabits?, [String])) {
        isAnalysing = true
        status = "Analyseren…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (trials, habits, unreadable) = makeTrials()
            let result = Result { () -> FitReport in
                var report = try ProfileFitter.fit(trials)
                habits?.apply(to: &report.profile)
                return report
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isAnalysing = false
                let skipped = unreadable.isEmpty ? ""
                    : " Niet te lezen (geen HumanMouse-opname of CSV met t,x,y): \(unreadable.joined(separator: ", "))."
                switch result {
                case .success(let report):
                    self.setReport(report, source: source, trials: trials, habits: habits, saved: saved)
                    self.status += skipped
                case .failure(let error):
                    if !unreadable.isEmpty && trials.isEmpty {
                        self.status = "Analyse niet gelukt." + skipped
                    } else {
                        self.status = "Analyse mislukt: \(AppModel.describe(error))" + skipped
                    }
                }
            }
        }
    }

    /// An error in Dutch, for the status line and the calibration screen.
    static func describe(_ error: Error) -> String {
        switch error {
        case let FitError.notEnoughData(usable, needed):
            return "te weinig bruikbare bewegingen (\(usable), minimaal \(needed)). Neem langer op en beweeg tussen verschillende punten."
        case DriverError.notTrusted:
            return "HumanMouse heeft geen toestemming. Zet het aan onder Toegankelijkheid."
        case DriverError.userTookOver:
            return "je bewoog zelf de muis."
        case DriverError.cancelled:
            return "gestopt."
        case DriverError.eventCreationFailed:
            return "macOS kon de muisgebeurtenis niet aanmaken."
        case RecordingError.notARecording:
            return "dit is geen HumanMouse-opname."
        case let RecordingError.savedUnreadable(path, _):
            return "je opgeslagen bewegingen (\((path as NSString).lastPathComponent)) konden niet gelezen worden. Er is niets overschreven; maak een kopie van dat bestand of kies Begin opnieuw…"
        default:
            return error.localizedDescription
        }
    }

    private func forgetReport() {
        report = nil
        reportSource = ""
        lastTrials = []
        lastHabits = nil
        lastIsSaved = false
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
            let result = Result { () -> (FitReport, TrainingData) in
                try ProfileStore.addToPersonalRecording(newTrials, habits: newHabits,
                                                        source: "Alle opgeslagen bewegingen")
                let data = TrainingData.collect()
                var report = (try? ProfileFitter.fit(data.trials)) ?? fallback!
                data.habits?.apply(to: &report.profile)
                try ProfileStore.savePersonal(report.profile)
                return (report, data)
            }
            let library = (try? result.get()).map { MotionLibrary(trials: $0.1.trials) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isAnalysing = false
                switch result {
                case let .success((report, data)):
                    let all = data.trials
                    self.personal = report.profile
                    self.personalLibrary = library?.isUsable == true ? library : nil
                    self.savedTrials = all
                    self.trainingFiles = data.files
                    self.trainingLeftOut = data.leftOut
                    self.savedInAppCount = data.savedCount
                    self.setReport(report, source: "Mijn profiel: \(all.count) bewegingen samen", trials: all,
                                   habits: data.habits, saved: true)
                    self.choice = .mine
                    self.status = "Opgeslagen. Mijn profiel is opnieuw geleerd op al je \(all.count) opgeslagen bewegingen."
                    self.regeneratePreview()
                case let .failure(error):
                    self.status = "Opslaan mislukt: \(AppModel.describe(error))"
                }
            }
        }
    }

    /// Forgets Mijn profiel and all movements saved in the app, to start over. Files in the
    /// training folder are yours and stay; the profile is then learned again from only those.
    func clearPersonal() {
        try? FileManager.default.removeItem(at: ProfileStore.personalRecordingURL)
        try? FileManager.default.removeItem(at: ProfileStore.personalProfileURL)
        personal = nil
        personalLibrary = nil
        savedTrials = []
        savedInAppCount = 0
        if lastIsSaved { forgetReport() }
        if trainingFiles.isEmpty {
            if choice == .mine { choice = .standard }
            status = "Mijn profiel en de opgeslagen bewegingen zijn gewist"
        } else {
            status = "Opgeslagen bewegingen gewist. Mijn profiel wordt opnieuw geleerd uit je trainingsmap…"
            loadSavedMovements()
        }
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
