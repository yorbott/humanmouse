#if os(macOS)
import CoreGraphics
import Foundation
#if SWIFT_PACKAGE
import HumanMotion  // separate module under SwiftPM; same module with `make build-swiftc`
#endif

func runMacCommand(_ command: String, _ args: Arguments, session: MotionSession) throws {
    if command == "check" {
        if MacMouseDriver.isTrusted(prompt: true) {
            print("Accessibility permission: granted")
        } else {
            print("Accessibility permission: NOT granted — a system prompt should have opened.")
            print("Enable it under System Settings → Privacy & Security → Accessibility.")
        }
        return
    }
    if command == "record" {
        try runRecord(args)
        return
    }

    guard MacMouseDriver.isTrusted(prompt: true) else { throw DriverError.notTrusted }
    installInterruptHandler()

    let driver = MacMouseDriver()
    driver.guardEnabled = !args.flags.contains("no-guard")
    let width = try args.double("width", in: 1...400) ?? 24
    // Demo and idle vary the target size; with --width they vary around it, as in the app.
    let wanderWidths: ClosedRange<Double>? = args.options["width"] == nil ? nil
        : max(6, width / 1.8)...max(max(6, width / 1.8) + 1, min(400, width * 1.8))
    defer { driver.releaseHeldButton() }
    // Long-running commands drift in tempo and precision, like a person; --steady turns it off.
    if (command == "demo" || command == "idle") && !args.flags.contains("steady") {
        session.enableSlowVariation()
    }

    switch command {
    case "move":
        let n = try args.numbers(2, usage: "humanmouse move X Y")
        try moveTo(Vec2(n[0], n[1]), width: width, driver: driver, session: session)

    case "click":
        let n = try args.numbers(2, usage: "humanmouse click X Y [--right] [--double]")
        let button: CGMouseButton = args.flags.contains("right") ? .right : .left
        try moveTo(Vec2(n[0], n[1]), width: width, driver: driver, session: session)
        try driver.play(session.hover(at: driver.cursor, duration: session.preClickDwell()))
        try click(button, driver: driver, session: session, clickState: 1)
        if args.flags.contains("double") {
            try driver.play(session.hover(at: driver.cursor, duration: session.doubleClickGap()))
            try click(button, driver: driver, session: session, clickState: 2)
        }

    case "drag":
        let n = try args.numbers(4, usage: "humanmouse drag X1 Y1 X2 Y2")
        try moveTo(Vec2(n[0], n[1]), width: width, driver: driver, session: session)
        try driver.play(session.hover(at: driver.cursor, duration: session.preClickDwell()))
        try driver.press(.left)
        // Brief settle after pressing, before the drag starts.
        try driver.play(session.hover(at: driver.cursor, duration: session.uniform(0.08...0.18)))
        let normalSpeed = session.profile.speedFactor
        session.profile.speedFactor = normalSpeed * session.profile.dragSpeedFactor
        defer { session.profile.speedFactor = normalSpeed }
        try driver.play(session.move(from: driver.cursor, to: Vec2(n[2], n[3]), targetWidth: width))
        try driver.play(session.hover(at: driver.cursor, duration: session.preClickDwell()))
        try driver.release(.left)

    case "demo":
        let count = try args.int("count") ?? 10
        guard count >= 1 else { throw CLIError("--count must be at least 1") }
        print("demo: \(count) steps over all displays (seed \(session.seed)). Grab the mouse or press Ctrl-C to stop.")
        try IdleWander.run(driver: driver, session: session, options: wanderOptions(args), style: .demo,
                           widthRange: wanderWidths ?? 14...120, steps: count) { i in print("  step \(i)") }

    case "idle":
        let after = try args.double("after", in: 1...86_400) ?? 120
        let options = wanderOptions(args)
        print("idle mode: starts after \(Int(after)) s without mouse or keyboard input" + (options.clicks ? "" : ", never clicks") + ",")
        print("stops as soon as you use the mouse or keyboard. Ctrl-C to quit.")
        let keepAwake = args.flags.contains("keep-awake")
        let awakeToken = keepAwake ? ScreenWatch.keepAwake() : nil
        defer { if let token = awakeToken { ScreenWatch.allowRest(token) } }
        while true {
            while UserActivity.secondsIdle() < after || ScreenWatch.shared.screenLocked()
                    || (!keepAwake && ScreenWatch.shared.screenResting()) { sleep(2) }
            var deadline: Date? = nil
            if !keepAwake, let timeout = ScreenWatch.restTimeout() {
                deadline = Date().addingTimeInterval(max(0, timeout - UserActivity.secondsIdle()))
            }
            print("no input for \(Int(after)) s: moving")
            driver.shouldStop = { [weak driver] in
                (driver?.userIsBack() ?? false) || ScreenWatch.shared.screenLocked()
                    || (!keepAwake && ScreenWatch.shared.screenResting()) || deadline.map { Date() >= $0 } ?? false
            }
            do {
                try IdleWander.run(driver: driver, session: session, options: options, style: .idle,
                                   widthRange: wanderWidths ?? 16...80)
            } catch DriverError.userTookOver {
                print("welcome back: stopped, waiting for inactivity again")
            } catch DriverError.cancelled {
                if let d = deadline, Date() >= d {
                    // Let the screen sleep; start again only after the user was back.
                    print("the screen may sleep now: waiting until you are back")
                    let rested = Date()
                    while UserActivity.secondsIdle() >= Date().timeIntervalSince(rested) { sleep(2) }
                } else {
                    print("welcome back: stopped, waiting for inactivity again")
                }
            }
        }

    default:
        throw CLIError("unknown command '\(command)'")
    }
}

private func wanderOptions(_ args: Arguments) -> WanderOptions {
    WanderOptions(stayInArea: args.flags.contains("stay-in-area"), clicks: args.flags.contains("clicks"),
                  middleDrag: args.flags.contains("middle-drag"), scroll: args.flags.contains("scroll"))
}

private func moveTo(_ target: Vec2, width: Double, driver: MacMouseDriver, session: MotionSession) throws {
    let start = driver.syncCursor()
    try driver.play(session.move(from: start, to: target, targetWidth: width))
}

private func click(_ button: CGMouseButton, driver: MacMouseDriver, session: MotionSession, clickState: Int64) throws {
    try driver.press(button, clickState: clickState)
    // The hand keeps its tremor while the button is down; usually this moves 0 pixels.
    try driver.play(session.hover(at: driver.cursor, duration: session.clickHold()))
    try driver.release(button, clickState: clickState)
}

/// Polls the real cursor at ~1 kHz and stores every change, for comparison with generated motion.
private func runRecord(_ args: Arguments) throws {
    let seconds = try args.double("seconds", in: 1...3600) ?? 10
    print(String(format: "recording for %.0f s — move your mouse...", seconds))
    var samples: [TrajectorySample] = []
    let start = DispatchTime.now().uptimeNanoseconds
    var last = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    while true {
        let t = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        if t >= seconds { break }
        let p = MacMouseDriver.currentLocation()
        if p != last {
            samples.append(TrajectorySample(t: t, position: Vec2(Double(p.x), Double(p.y))))
            last = p
        }
        usleep(1000)
    }
    print("\(samples.count) samples: \(TrajectoryStats(samples))")
    if let csv = args.options["csv"] { try writeFile(csv, TrajectoryCSV.encode(samples)) }
    if let svg = args.options["svg"] { try writeFile(svg, SVGRenderer.render([samples], title: "recording")) }
}
#endif
