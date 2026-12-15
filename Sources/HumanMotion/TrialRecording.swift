import Foundation

/// Raw movements (from calibration, a free recording or a CSV import) saved as JSON,
/// so they can be analysed again later or shared to tune the motion model.
public struct TrialRecording: Codable, Sendable {
    public static let formatName = "humanmouse-recording"

    public var format: String
    public var version: Int
    public var created: Date
    /// Where the movements came from, e.g. "Kalibratie (40 bewegingen)".
    public var source: String
    public var trials: [Trial]
    /// Click and scroll habits counted during free recordings (absent in older files).
    public var habits: InputHabits?

    public init(source: String, trials: [Trial], habits: InputHabits? = nil, created: Date = Date()) {
        format = TrialRecording.formatName
        version = 1
        self.created = created
        self.source = source
        self.trials = trials
        self.habits = habits
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> TrialRecording {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recording = try decoder.decode(TrialRecording.self, from: data)
        guard recording.format == formatName else { throw RecordingError.notARecording }
        return recording
    }

    public func save(to url: URL) throws {
        try encoded().write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> TrialRecording {
        try decode(Data(contentsOf: url))
    }
}

public enum RecordingError: Error, CustomStringConvertible {
    case notARecording
    /// The saved movements exist but could not be read; they were left as they are.
    case savedUnreadable(path: String, reason: String)

    public var description: String {
        switch self {
        case .notARecording:
            return "not a humanmouse recording (expected format \"\(TrialRecording.formatName)\")"
        case let .savedUnreadable(path, reason):
            return "the saved movements in \(path) could not be read (\(reason)); nothing was overwritten"
        }
    }
}
