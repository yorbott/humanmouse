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
    let width = try args.double("width") ?? 24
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
        let bounds = MacMouseDriver.mainDisplayBounds().insetBy(dx: 80, dy: 80)
        print("demo: \(count) movements (seed \(session.seed)). Grab the mouse or press Ctrl-C to stop.")
        for i in 0..<max(count, 1) {
            let target = Vec2(
                session.uniform(Double(bounds.minX)...Double(bounds.maxX)),
                session.uniform(Double(bounds.minY)...Double(bounds.maxY)))
            let w = session.uniform(14...120)
            driver.syncCursor()
            let samples = session.move(from: driver.cursor, to: target, targetWidth: w)
            print(String(format: "  %2ld → (%.0f, %.0f) width %.0f  %@", i + 1, target.x, target.y, w,
                         TrajectoryStats(samples).description))
            try driver.play(samples)
            try driver.play(session.hover(at: driver.cursor, duration: session.thinkingPause()))
        }

    case "idle":
        let after = try args.double("after") ?? 120
        print("idle mode: starts after \(Int(after)) s without mouse or keyboard input, never clicks,")
        print("stops as soon as you use the mouse or keyboard. Ctrl-C to quit.")
        while true {
            while UserActivity.secondsIdle() < after { sleep(2) }
            print("no input for \(Int(after)) s: moving")
            driver.shouldStop = { UserActivity.secondsSinceKeyboardOrClick() < 1 }
            do {
                try IdleWander.run(driver: driver, session: session, bounds: MacMouseDriver.mainDisplayBounds())
            } catch DriverError.userTookOver {
                print("welcome back: stopped, waiting for inactivity again")
            } catch DriverError.cancelled {
                print("welcome back: stopped, waiting for inactivity again")
            }
        }

    default:
        throw CLIError("unknown command '\(command)'")
    }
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
    let seconds = try args.double("seconds") ?? 10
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
