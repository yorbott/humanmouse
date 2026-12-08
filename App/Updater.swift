import AppKit
import Foundation

/// Updates the app from the folder it was built from: `git pull` and `make app` there,
/// then a restart into the new build. `make app` records that folder in Info.plist.
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(changes: [String])
        case updating(step: String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?

    /// The git checkout the app was built from, if it still exists.
    let sourceDirectory: URL?
    /// The commit this build was made from.
    let currentCommit: String
    /// Built without a fixed signing identity: macOS may ask for permission again.
    let signedAdHoc: Bool

    private var timer: Timer?

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        if let path = info["HMSourceDirectory"] as? String,
           FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) {
            sourceDirectory = URL(fileURLWithPath: path)
        } else {
            sourceDirectory = nil
        }
        currentCommit = info["HMSourceCommit"] as? String ?? "onbekend"
        signedAdHoc = (info["HMSignIdentity"] as? String ?? "-") == "-"
    }

    var canUpdate: Bool { sourceDirectory != nil }

    var updateAvailable: Bool {
        if case .available = state { return true }
        return false
    }

    /// Something worth showing in the sidebar and the menu bar panel.
    var needsAttention: Bool {
        switch state {
        case .available, .updating, .failed: return true
        default: return false
        }
    }

    var isBusy: Bool {
        switch state {
        case .checking, .updating: return true
        default: return false
        }
    }

    /// Checks shortly after launch and then every few hours, quietly.
    func startAutomaticChecks() {
        guard canUpdate, timer == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.check(quiet: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { [weak self] _ in
            self?.check(quiet: true)
        }
    }

    /// Fetches and compares with the remote branch. Quiet checks leave errors unshown.
    func check(quiet: Bool = false) {
        guard let dir = sourceDirectory, !isBusy else { return }
        let before = state
        state = .checking
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fetch = Updater.shell("git fetch --quiet", in: dir)
            let log = Updater.shell("git log --format=%s HEAD..@{u}", in: dir)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.lastChecked = Date()
                if fetch.status != 0 || log.status != 0 {
                    let message = Updater.lastLine(fetch.status != 0 ? fetch.output : log.output)
                    self.state = quiet ? before : .failed("Controleren mislukt: \(message)")
                    return
                }
                let changes = log.output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
                self.state = changes.isEmpty ? .upToDate : .available(changes: changes)
            }
        }
    }

    /// Pulls, rebuilds and restarts. On failure the running app stays as it is.
    func update() {
        guard let dir = sourceDirectory, !isBusy else { return }
        state = .updating(step: "Nieuwste versie ophalen…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pull = Updater.shell("git pull --ff-only", in: dir)
            guard pull.status == 0 else {
                self?.finish(.failed("Ophalen mislukt: \(Updater.lastLine(pull.output))"))
                return
            }
            DispatchQueue.main.async { self?.state = .updating(step: "Bouwen… (duurt een minuut of twee)") }
            let build = Updater.shell("make app", in: dir)
            guard build.status == 0 else {
                self?.finish(.failed("Bouwen mislukt: \(Updater.firstError(build.output))"))
                return
            }
            DispatchQueue.main.async { self?.state = .updating(step: "Herstarten…") }
            let built = dir.appendingPathComponent("dist/HumanMouse.app").standardizedFileURL
            let running = Bundle.main.bundleURL.standardizedFileURL
            if running.path != built.path {
                // Running from elsewhere (e.g. /Programma's): put the new build there too.
                DispatchQueue.main.async { self?.state = .updating(step: "Installeren in \(running.deletingLastPathComponent().lastPathComponent)…") }
                do {
                    try Updater.install(built, over: running)
                } catch {
                    self?.finish(.failed("Installeren mislukt: \(error.localizedDescription)"))
                    return
                }
            }
            DispatchQueue.main.async { self?.state = .updating(step: "Herstarten…") }
            Updater.relaunch(app: running.path)
        }
    }

    /// Replaces the app at `target` with a copy of `source` in one swap, so there is never
    /// a half-copied app. The running process keeps its own files until it quits.
    private static func install(_ source: URL, over target: URL) throws {
        let fm = FileManager.default
        let staging = target.deletingLastPathComponent().appendingPathComponent(".HumanMouse-update.app")
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        try fm.copyItem(at: source, to: staging)
        _ = try fm.replaceItemAt(target, withItemAt: staging)
    }

    private func finish(_ state: State) {
        DispatchQueue.main.async { self.state = state }
    }

    /// Opens the new build once this process has quit.
    private static func relaunch(app: String) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; open \"\(app)\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        try? process.run()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    /// Runs a command in a login shell, so PATH matches the Terminal (git, make, swiftc).
    private static func shell(_ command: String, in dir: URL) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"  // never wait for a password prompt nobody sees
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func lastLine(_ text: String) -> String {
        text.split(separator: "\n").last.map(String.init) ?? "onbekende fout"
    }

    /// The first compiler error, or else the last line.
    private static func firstError(_ text: String) -> String {
        text.split(separator: "\n").first { $0.contains("error:") }.map(String.init) ?? lastLine(text)
    }
}
