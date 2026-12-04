import AppKit
import CoreGraphics
import IOKit
import IOKit.pwr_mgt

/// "Screen off" that PadKey can always undo.
///
/// `pmset displaysleepnow` / idle display sleep put the displays to real sleep, and with the lid closed
/// (external monitor only) macOS wakes them only on physical input: IOPMAssertionDeclareUserActivity,
/// caffeinate -u, CGEvent posts and IOHIDPostEvent all leave them dark. So PadKey never lets that happen:
/// - while a phone is connected, or whenever the lid is closed, it holds PreventUserIdleDisplaySleep;
/// - instead, "Screen off" and (lid closed) the user's display-sleep idle time blank the displays
///   (gamma ramp to black), which Wake, PadKey input (idle blank only) or real local input undo.
/// Gamma resets on its own if PadKey quits or crashes.
final class Blackout {
    static let shared = Blackout()
    /// Marks events PadKey injects, so only real local input lifts a manual blackout.
    static let injectedTag: Int64 = 0x5061644B   // "PadK"

    private(set) var on = false
    /// The current blackout came from idle time (not the Screen off button): any PadKey input lifts it.
    private var idle = false
    private var monitor: Any?
    private var noIdleSleep: IOPMAssertionID = 0
    private var phones = false
    private var clamshell = false
    private var lastInput = Date()
    private var idleLimit: TimeInterval = 600   // the Mac's "turn display off after" (pmset displaysleep), 0 = never
    private var limitReadAt = Date.distantPast
    private var timer: DispatchSourceTimer?

    private init() {
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            // A display was added / woke / changed mode: its gamma was reset, blank it again.
            if !flags.contains(.beginConfigurationFlag) {
                DispatchQueue.main.async { if Blackout.shared.on { Blackout.shared.apply() } }
            }
        }, nil)
    }

    /// Call once at launch (main queue): starts the lid / idle watcher.
    func start() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 15)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func set(_ black: Bool, idle: Bool = false) {
        if black == on { if black && !idle { self.idle = false }; return }
        on = black
        self.idle = black && idle
        if black {
            apply()
            // Someone at the Mac (real keyboard / mouse / trackpad) gets the screen back.
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel]) { e in
                if e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Blackout.injectedTag { Blackout.shared.set(false) }
            }
        } else {
            CGDisplayRestoreColorSyncSettings()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            Blackout.wake()
        }
        lastInput = Date()
    }

    /// Pointer / key / text from a phone: counts as activity and lifts an idle blank (not the Screen off button).
    func noteInput() {
        lastInput = Date()
        if on && idle { set(false) }
    }

    /// A phone connected / the last one left.
    func phonesConnected(_ any: Bool) {
        phones = any
        if !any && on && !idle { set(false) }   // nobody left to press Wake
        updateAssertion()
    }

    private func tick() {
        clamshell = Blackout.lidClosed()
        updateAssertion()
        if Date().timeIntervalSince(limitReadAt) > 300 { idleLimit = Blackout.displaySleepSetting(); limitReadAt = Date() }
        // Lid open with no phone: normal macOS display sleep is fine (it can be woken), so no idle blank.
        guard !on, idleLimit > 0, clamshell || phones else { return }
        let local = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if min(local, Date().timeIntervalSince(lastInput)) >= idleLimit { set(true, idle: true) }
    }

    private func updateAssertion() {
        let keep = phones || clamshell
        if keep, noIdleSleep == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "PadKey: keep display wakeable" as CFString, &noIdleSleep)
        } else if !keep, noIdleSleep != 0 {
            IOPMAssertionRelease(noIdleSleep)
            noIdleSleep = 0
            if on && idle { set(false) }   // lid opened: hand idle sleep back to macOS
        }
    }

    private func apply() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        for d in ids.prefix(Int(n)) { CGSetDisplayTransferByFormula(d, 0, 0, 1, 0, 0, 1, 0, 0, 1) }   // max 0 = black
    }

    /// Best effort for displays that are really asleep (works with the lid open; shows the lock screen if locked).
    static func wake() {
        var aid: IOPMAssertionID = 0
        if IOPMAssertionDeclareUserActivity("PadKey wake" as CFString, kIOPMUserActiveLocal, &aid) == kIOReturnSuccess {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { IOPMAssertionRelease(aid) }
        }
    }

    static func lidClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let v = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (v as? Bool) ?? false
    }

    /// Seconds from `pmset -g` displaysleep (minutes; 0 = never).
    static func displaySleepSetting() -> TimeInterval {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g"]
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return 600 }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        for line in out.split(separator: "\n") {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if f.count >= 2, f[0] == "displaysleep", let m = Double(f[1]) { return m * 60 }
        }
        return 600
    }

    /// Reported to phones in every pong as `dark`.
    var dark: Bool { on || CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
}
