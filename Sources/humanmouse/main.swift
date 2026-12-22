import Foundation
#if SWIFT_PACKAGE
import HumanMotion  // separate module under SwiftPM; same module with `make build-swiftc`
#endif

let usage = """
humanmouse — human-like mouse movement for macOS (Intel and Apple Silicon)

USAGE
  humanmouse move X Y                 move the cursor to (X, Y)
  humanmouse click X Y [--right] [--double]
                                      move to (X, Y) and click
  humanmouse drag X1 Y1 X2 Y2         move to (X1, Y1), press, drag to (X2, Y2), release
  humanmouse demo [--count N]         move between random points on all displays
                                      (target sizes vary around --width, if given)
  humanmouse idle [--after SECONDS]   move now and then after SECONDS without input (default 120);
                                      stops when you use the mouse or keyboard
      demo/idle behaviour (all off by default):
        --stay-in-area  stay in one area for a while, with shorter pauses there
        --clicks        really click (mostly left, sometimes right; never near menu bar or Dock)
        --middle-drag   sometimes hold the middle button while moving
        --scroll        now and then turn the scroll wheel
        --keep-awake    idle: keep moving when the screen would sleep (keeps it awake);
                        default: stop then, so the display can turn off
  humanmouse record [--seconds S] [--csv out.csv] [--svg out.svg]
                                      record your own mouse movement for comparison
  humanmouse check                    check (and request) the Accessibility permission

  humanmouse simulate X0 Y0 X1 Y1 [--runs N] [--svg out.svg] [--csv out.csv]
                                      generate trajectories without moving the cursor
  humanmouse stats file.csv           kinematic statistics of a recorded/simulated trajectory
  humanmouse plot file.csv [more.csv ...] --svg out.svg
                                      render CSV trajectories as an SVG
  humanmouse learn file.csv|rec.json [more ...] [--width W] [--out profile.json]
                                      learn your style from CSV recordings or recordings exported
                                      from the app; saves it as profile "mine"

OPTIONS
  --width W        target size in points (default 24; bigger = faster, less careful)
  --profile NAME   standard | relaxed | precise | fast | trackpad | mine
  --profile-file F use a profile saved as JSON
  --speed F        tempo multiplier (e.g. 1.3 = 30% faster)
  --rate HZ        mouse report rate (default 125, gaming mice 500–1000)
  --hand left|right
  --seed N         reproduce an exact movement
  --no-guard       do not abort when you move the real mouse during playback
  --steady         demo/idle: keep tempo and target size constant (default: they drift slowly)

Coordinates are macOS global points: (0, 0) is the top-left of the main display.
Stop any time with Ctrl-C, or just grab the mouse: playback aborts when it detects you.
"""

let args = Arguments(Array(CommandLine.arguments.dropFirst()))

guard let command = args.positional.first, !args.flags.contains("help") else {
    print(usage)
    exit(0)
}

var commandArgs = args
commandArgs.positional.removeFirst()

do {
    try commandArgs.validate()
    let profile = try commandArgs.profile()
    let session = MotionSession(profile: profile, seed: try commandArgs.seed(), library: commandArgs.library())

    switch command {
    case "simulate":
        try runSimulate(commandArgs, session: session)
    case "stats":
        try runStats(commandArgs)
    case "plot":
        try runPlot(commandArgs)
    case "learn":
        try runLearn(commandArgs)
    case "move", "click", "drag", "demo", "idle", "record", "check":
        #if os(macOS)
        try runMacCommand(command, commandArgs, session: session)
        #else
        throw CLIError("'\(command)' only works on macOS; 'simulate', 'stats' and 'plot' work everywhere")
        #endif
    case "help":
        print(usage)
    default:
        throw CLIError("unknown command '\(command)'. Run 'humanmouse help'.")
    }
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}

// MARK: - Portable commands

func runSimulate(_ args: Arguments, session: MotionSession) throws {
    let n = try args.numbers(4, usage: "humanmouse simulate X0 Y0 X1 Y1 [--runs N] [--svg out.svg] [--csv out.csv]")
    let origin = Vec2(n[0], n[1])
    let target = Vec2(n[2], n[3])
    let width = try args.double("width", in: 1...400) ?? 24
    let runs = try max(1, min(args.int("runs") ?? 5, 50))

    print("seed \(session.seed)")
    var trajectories: [[TrajectorySample]] = []
    for i in 0..<runs {
        // Each run starts at the origin with the noise state carried over, like repeated trials.
        var samples = [TrajectorySample(t: 0, position: origin)]
        samples += session.move(from: origin, to: target, targetWidth: width)
        trajectories.append(samples)
        print("run \(i + 1): \(TrajectoryStats(samples))")
    }
    if let csv = args.options["csv"] { try writeFile(csv, TrajectoryCSV.encode(trajectories[0])) }
    if let svg = args.options["svg"] {
        try writeFile(svg, SVGRenderer.render(
            trajectories, target: target, targetWidth: width,
            title: "humanmouse simulate — \(runs) runs, seed \(session.seed)"))
    }
}

func runStats(_ args: Arguments) throws {
    guard !args.positional.isEmpty else { throw CLIError("usage: humanmouse stats file.csv") }
    for path in args.positional {
        let samples = TrajectoryCSV.decode(try readFile(path))
        print("\(path): \(TrajectoryStats(samples))")
    }
}

func runPlot(_ args: Arguments) throws {
    guard !args.positional.isEmpty, let out = args.options["svg"] else {
        throw CLIError("usage: humanmouse plot file.csv [more.csv ...] --svg out.svg")
    }
    let trajectories = try args.positional.map { TrajectoryCSV.decode(try readFile($0)) }
    try writeFile(out, SVGRenderer.render(trajectories, title: args.positional.joined(separator: ", ")))
}

func runLearn(_ args: Arguments) throws {
    guard !args.positional.isEmpty else {
        throw CLIError("usage: humanmouse learn file.csv [more.csv ...] [--width W] [--out profile.json]")
    }
    let width = try args.double("width", in: 1...400) ?? 24
    var trials: [Trial] = []
    var habits: InputHabits?
    for path in args.positional {
        let found: [Trial]
        if path.lowercased().hasSuffix(".json") {
            // A recording exported from the app (calibration keeps the real targets and sizes).
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let recording = try TrialRecording.load(from: url)
            found = recording.trials
            habits = InputHabits.merge(habits, recording.habits)
        } else {
            found = MovementSegmenter.trials(from: TrajectoryCSV.decode(try readFile(path)), assumedWidth: width)
        }
        print("\(path): \(found.count) movements")
        trials += found
    }
    print("fitting a profile to \(trials.count) movements...")
    var report = try ProfileFitter.fit(trials)
    if let habits = habits {
        habits.apply(to: &report.profile)
        print("clicks and scrolling: \(habits.summary)")
    }
    print(LearnReportFormatter.table(report.library?.applied(to: report) ?? report))
    for note in report.notes { print("note: \(note)") }
    if let out = args.options["out"] {
        try ProfileStore.save(report.profile, to: URL(fileURLWithPath: (out as NSString).expandingTildeInPath))
        print("wrote \(out)  (use with --profile-file \(out))")
    } else {
        // Movements first: if the saved ones cannot be read, nothing at all is changed.
        try ProfileStore.addToPersonalRecording(trials, habits: habits,
                                                source: args.positional.joined(separator: ", "))
        let training = TrainingData.collect()
        var profile = report.profile
        if training.trials.count > trials.count {
            // Like the app: learn again on all saved movements and the training folder together,
            // so the profile matches the library that "mine" generates its movements from.
            print("learning again on all \(training.trials.count) saved movements...")
            if var all = try? ProfileFitter.fit(training.trials) {
                training.habits?.apply(to: &all.profile)
                profile = all.profile
            } else {
                print("note: could not learn on all saved movements; using these files only")
            }
        }
        try ProfileStore.savePersonal(profile)
        print("saved as your personal profile: \(ProfileStore.personalProfileURL.path)  (use with --profile mine)")
    }
}
