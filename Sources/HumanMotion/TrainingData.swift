import Foundation

/// Everything profile "mine" learns from: the recordings you put in the training folder,
/// plus the movements saved from the app. The folder is optional: without files in it, only
/// the saved movements count. Files in the folder are only ever read, never changed.
public struct TrainingData: Sendable {
    /// The most movements to learn from. More makes a richer library, but learning slower.
    public static let limit = 1600

    /// A file in the training folder, and what came out of it.
    public struct File: Sendable, Equatable {
        public enum Problem: Sendable, Equatable {
            /// A learned profile: settings only, without the movements.
            case isProfile
            case unreadable
        }

        public var name: String
        /// Movements in the file, whether or not they were already counted elsewhere.
        public var movements: Int
        public var problem: Problem?
    }

    /// What to learn from: at most `limit` movements, each once.
    public private(set) var trials: [Trial] = []
    public private(set) var habits: InputHabits?
    public private(set) var files: [File] = []
    /// Movements left out because there were more than `limit`.
    public private(set) var leftOut = 0
    /// Movements saved from the app, also when they are in the folder too.
    public private(set) var savedCount = 0
    /// The movements saved from the app exist but could not be read.
    public private(set) var savedUnreadable = false

    /// ~/Library/Application Support/humanmouse/training
    public static var folderURL: URL {
        ProfileStore.personalProfileURL.deletingLastPathComponent().appendingPathComponent("training", isDirectory: true)
    }

    /// Reads the folder and the saved movements. A movement that is in several files counts
    /// once. Above `limit` the folder goes first, since you chose those files yourself: the
    /// newest files, and after them the most recently saved movements.
    public static func collect(folder: URL = folderURL, saved savedURL: URL = ProfileStore.personalRecordingURL,
                               limit: Int = limit) -> TrainingData {
        var data = TrainingData()
        var seen = Seen()
        var fromFolder: [(created: Date, trials: [Trial])] = []

        for url in recordings(in: folder) {
            var file = File(name: url.lastPathComponent, movements: 0, problem: nil)
            if let recording = read(url) {
                file.movements = recording.trials.count
                if recording.trials.isEmpty { file.problem = .unreadable }
                let new = recording.trials.filter { seen.insert($0) }
                fromFolder.append((recording.created, new))
                // A file that adds nothing new would only count the same clicks twice.
                if !new.isEmpty { data.habits = InputHabits.merge(data.habits, recording.habits) }
            } else {
                file.problem = isProfile(url) ? .isProfile : .unreadable
            }
            data.files.append(file)
        }

        var saved: [Trial] = []
        if FileManager.default.fileExists(atPath: savedURL.path) {
            if let recording = try? TrialRecording.load(from: savedURL) {
                data.savedCount = recording.trials.count
                saved = recording.trials.filter { seen.insert($0) }
                if !saved.isEmpty { data.habits = InputHabits.merge(data.habits, recording.habits) }
            } else {
                data.savedUnreadable = true
            }
        }

        let folderTrials = fromFolder.sorted { $0.created < $1.created }.flatMap { $0.trials }.suffix(limit)
        data.trials = saved.suffix(limit - folderTrials.count) + folderTrials
        data.leftOut = fromFolder.reduce(saved.count) { $0 + $1.trials.count } - data.trials.count
        return data
    }

    /// Changes when a file in the folder is added, removed or modified; empty without files.
    /// Only looks at names, sizes and dates, so it is cheap enough to check often.
    public static func fingerprint(of folder: URL = folderURL) -> String {
        recordings(in: folder).map { url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(url.lastPathComponent)|\(size)|\(Int(modified))"
        }.joined(separator: "\n")
    }

    /// The .json and .csv files directly in the folder, by name.
    private static func recordings(in folder: URL) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return found
            .filter { ["json", "csv"].contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func read(_ url: URL) -> TrialRecording? {
        if url.pathExtension.lowercased() == "json" { return try? TrialRecording.load(from: url) }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return TrialRecording(source: url.lastPathComponent,
                              trials: MovementSegmenter.trials(from: TrajectoryCSV.decode(text)),
                              created: attributes?[.modificationDate] as? Date ?? Date(timeIntervalSince1970: 0))
    }

    private static func isProfile(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["fittsA"] != nil
    }

    /// Movements seen so far. Looks up candidates by a cheap key first: comparing every
    /// movement with every other one in full gets slow with this many.
    private struct Seen {
        private struct Key: Hashable {
            var start: Vec2
            var target: Vec2
            var count: Int
        }
        private var groups: [Key: [Trial]] = [:]

        /// Whether the movement is new; remembers it.
        mutating func insert(_ trial: Trial) -> Bool {
            let key = Key(start: trial.start, target: trial.target, count: trial.samples.count)
            guard groups[key]?.contains(trial) != true else { return false }
            groups[key, default: []].append(trial)
            return true
        }
    }
}
