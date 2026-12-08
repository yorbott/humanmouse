import Foundation
#if SWIFT_PACKAGE
import HumanMotion  // separate module under SwiftPM; same module with `make build-swiftc`
#endif

struct CLIError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// Minimal argument parser: positionals, `--key value` options and `--flag` switches.
struct Arguments {
    static let valued: Set<String> = [
        "width", "seed", "profile", "profile-file", "out", "speed", "rate", "count", "svg", "csv", "runs", "seconds", "hand", "after",
    ]

    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ argv: [String]) {
        var i = 0
        while i < argv.count {
            let a = argv[i]
            if a.hasPrefix("--") {
                let key = String(a.dropFirst(2))
                if Arguments.valued.contains(key), i + 1 < argv.count {
                    options[key] = argv[i + 1]
                    i += 1
                } else {
                    flags.insert(key)
                }
            } else {
                positional.append(a)
            }
            i += 1
        }
    }

    func double(_ key: String) throws -> Double? {
        guard let raw = options[key] else { return nil }
        guard let v = Double(raw), v.isFinite else { throw CLIError("--\(key) expects a number, got '\(raw)'") }
        return v
    }

    func int(_ key: String) throws -> Int? {
        guard let raw = options[key] else { return nil }
        guard let v = Int(raw) else { throw CLIError("--\(key) expects an integer, got '\(raw)'") }
        return v
    }

    func numbers(_ count: Int, usage: String) throws -> [Double] {
        guard positional.count >= count else { throw CLIError("usage: \(usage)") }
        return try positional.prefix(count).map { raw in
            guard let v = Double(raw), v.isFinite else { throw CLIError("'\(raw)' is not a number. usage: \(usage)") }
            return v
        }
    }

    /// Your recorded movements, used with --profile mine.
    func library() -> MotionLibrary? {
        guard options["profile-file"] == nil, options["profile"]?.lowercased() == "mine" else { return nil }
        return ProfileStore.loadPersonalLibrary()
    }

    func profile() throws -> HumanProfile {
        var p = HumanProfile.standard
        if let path = options["profile-file"] {
            p = try ProfileStore.load(from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } else if let name = options["profile"] {
            if name.lowercased() == "mine" {
                guard let mine = ProfileStore.loadPersonal() else {
                    throw CLIError("no personal profile yet: run 'humanmouse learn' or calibrate in the app")
                }
                p = mine
            } else {
                guard let named = HumanProfile.named(name) else {
                    throw CLIError("unknown profile '\(name)' (choose: standard, relaxed, precise, fast, trackpad, mine)")
                }
                p = named
            }
        }
        if let speed = try double("speed") {
            guard speed > 0.1, speed < 5 else { throw CLIError("--speed must be between 0.1 and 5") }
            p.speedFactor *= speed
        }
        if let rate = try double("rate") {
            guard rate >= 30, rate <= 2000 else { throw CLIError("--rate must be between 30 and 2000 Hz") }
            p.pollingRate = rate
        }
        if let hand = options["hand"] {
            switch hand.lowercased() {
            case "left", "l": p.handedness = -1
            case "right", "r": p.handedness = 1
            default: throw CLIError("--hand expects left or right")
            }
        }
        return p
    }

    func seed() throws -> UInt64? {
        guard let raw = options["seed"] else { return nil }
        guard let v = UInt64(raw) else { throw CLIError("--seed expects a non-negative integer") }
        return v
    }
}

func writeFile(_ path: String, _ contents: String) throws {
    try contents.write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
    print("wrote \(path)")
}

func readFile(_ path: String) throws -> String {
    try String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)
}
