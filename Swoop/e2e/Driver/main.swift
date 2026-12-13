import CoreGraphics
import Foundation
import AppKit

// Synthetic input driver for the isolated GUI session.
// Coordinates are GLOBAL DISPLAY coordinates (top-left origin, y grows downward).
//
// Usage:
//   driver drag <x1> <y1> <x2> <y2> [steps] [stepDelayMs]   — press, move gradually, release
//   driver move <x> <y>
//   driver click <x> <y>
//   driver key <keycode> [cmd] [opt] [shift] [ctrl]         — e.g. `driver key 1 cmd opt` for ⌥⌘S
//
// A drag session only starts when the press is followed by *timed,
// continuous* movement — instant teleports don't trigger the drag manager.

func post(_ event: CGEvent?) {
    event?.post(tap: .cghidEventTap)
}

/// Mouse events carry NO modifiers unless a command asks for them. Left to the system they
/// inherit its modifier state, and after `key 1 cmd opt` (⌥⌘S) the ⌥ lingered into the next
/// drag — which Swoop rightly read as "take the whole shelf" (found 2026-09-25).
func mouseEvent(_ type: CGEventType, _ p: CGPoint, flags: CGEventFlags = []) -> CGEvent? {
    let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
    event?.flags = flags
    return event
}

func usage() -> Never {
    print("usage: driver drag x1 y1 x2 y2 [steps] [delayMs] | draghold x1 y1 x2 y2 holdMs | move x y | click x y | key code [cmd] [opt] [shift] [ctrl] | windows pid | access")
    exit(2)
}

let args = CommandLine.arguments.dropFirst()
guard let command = args.first else { usage() }
let rest = Array(args.dropFirst())

switch command {
case "move":
    guard rest.count >= 2, let x = Double(rest[0]), let y = Double(rest[1]) else { usage() }
    post(mouseEvent(.mouseMoved, CGPoint(x: x, y: y)))

case "click":
    guard rest.count >= 2, let x = Double(rest[0]), let y = Double(rest[1]) else { usage() }
    let p = CGPoint(x: x, y: y)
    post(mouseEvent(.mouseMoved, p))
    usleep(120_000)
    post(mouseEvent(.leftMouseDown, p))
    usleep(80_000)
    post(mouseEvent(.leftMouseUp, p))

case "drag":
    guard rest.count >= 4,
          let x1 = Double(rest[0]), let y1 = Double(rest[1]),
          let x2 = Double(rest[2]), let y2 = Double(rest[3]) else { usage() }
    let numeric = rest.prefix(while: { Double($0) != nil })
    let steps = numeric.count > 4 ? Int(numeric[4]) ?? 40 : 40
    let delayMs = numeric.count > 5 ? UInt32(numeric[5]) ?? 30 : 30
    // Optional trailing modifier tokens (⌥ forces copy, ⌘ forces move)
    var flags: CGEventFlags = []
    if rest.contains("opt") { flags.insert(.maskAlternate) }
    if rest.contains("cmd") { flags.insert(.maskCommand) }
    if rest.contains("ctrl") { flags.insert(.maskControl) }

    let start = CGPoint(x: x1, y: y1)
    post(mouseEvent(.mouseMoved, start))
    usleep(200_000)
    post(mouseEvent(.leftMouseDown, start, flags: flags))
    usleep(250_000) // hold before moving — required for the drag session to arm

    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let p = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
        let event = mouseEvent(.leftMouseDragged, p)
        if !flags.isEmpty { event?.flags = flags }
        post(event)
        usleep(delayMs * 1000)
    }
    usleep(300_000) // hover at destination so draggingUpdated settles
    let up = mouseEvent(.leftMouseUp, CGPoint(x: x2, y: y2))
    if !flags.isEmpty { up?.flags = flags }
    post(up)

case "draghold":
    // draghold x1 y1 x2 y2 holdMs — like drag, but waits holdMs at the destination with the
    // button still down before releasing, so a caller can look at the screen mid-drag.
    guard rest.count >= 5,
          let x1 = Double(rest[0]), let y1 = Double(rest[1]),
          let x2 = Double(rest[2]), let y2 = Double(rest[3]), let holdMs = UInt32(rest[4]) else { usage() }
    let start = CGPoint(x: x1, y: y1)
    post(mouseEvent(.mouseMoved, start))
    usleep(200_000)
    post(mouseEvent(.leftMouseDown, start))
    usleep(250_000)
    for i in 1...40 {
        let t = Double(i) / 40
        post(mouseEvent(.leftMouseDragged, CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)))
        usleep(30_000)
    }
    print("arrived"); fflush(stdout)
    usleep(holdMs * 1000)
    // `back`: carry the file back to where it started and release there, so nothing is dropped
    // anywhere (used on a real, non-test shelf).
    var end = CGPoint(x: x2, y: y2)
    if rest.contains("back") {
        for i in 1...40 {
            let t = Double(i) / 40
            post(mouseEvent(.leftMouseDragged, CGPoint(x: x2 + (x1 - x2) * t, y: y2 + (y1 - y2) * t)))
            usleep(30_000)
        }
        usleep(300_000)
        end = start
    }
    post(mouseEvent(.leftMouseUp, end))

case "windows":
    // windows <pid> — on-screen windows of that process: layer and bounds (top-left origin).
    // Public API; bounds and layer need no permission.
    guard let pid = rest.first.flatMap({ Int32($0) }) else { usage() }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        print("window layer=\(w[kCGWindowLayer as String] ?? "?") alpha=\(w[kCGWindowAlpha as String] ?? "?") x=\(Int(b["X"] ?? 0)) y=\(Int(b["Y"] ?? 0)) w=\(Int(b["Width"] ?? 0)) h=\(Int(b["Height"] ?? 0))")
    }
    exit(0)

case "access":
    // Can this process post synthetic input? (Accessibility, granted to the app that runs us.)
    print("postEvent=\(CGPreflightPostEventAccess())")
    exit(0)

case "key":
    guard let code = rest.first.flatMap({ UInt16($0) }) else { usage() }
    var flags: CGEventFlags = []
    if rest.contains("cmd") { flags.insert(.maskCommand) }
    if rest.contains("opt") { flags.insert(.maskAlternate) }
    if rest.contains("shift") { flags.insert(.maskShift) }
    if rest.contains("ctrl") { flags.insert(.maskControl) }
    let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
    down?.flags = flags
    let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    up?.flags = flags
    post(down)
    usleep(80_000)
    post(up)
    // Let go of the modifiers too, so nothing downstream sees them still held.
    let release = CGEvent(source: nil)
    release?.type = .flagsChanged
    release?.flags = []
    post(release)

default:
    usage()
}

print("ok")
