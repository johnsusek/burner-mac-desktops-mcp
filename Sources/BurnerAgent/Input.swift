import CoreGraphics
import Foundation

// Events go in at the session tap so they reach this login session even while it is switched out,
// and the pointer is never warped: a warp could move the cursor of whoever is on the console.
let eventSource = CGEventSource(stateID: .combinedSessionState)

func postMouse(_ type: CGEventType, _ at: CGPoint, _ button: CGMouseButton = .left, clicks: Int64 = 1) {
  let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: at, mouseButton: button)
  event?.setIntegerValueField(.mouseEventClickState, value: clicks)
  event?.post(tap: .cgSessionEventTap)
}

func move(to at: CGPoint) {
  postMouse(.mouseMoved, at)
  usleep(150_000)
}

// Smoothstep easing so hover submenus see a steady path, not a jump. A drag holds the left button down along it.
func glide(from start: CGPoint, to end: CGPoint, dragging: Bool = false) {
  let steps = max(10, Int(hypot(end.x - start.x, end.y - start.y) / 6))
  move(to: start)

  if dragging {
    postMouse(.leftMouseDown, start)
    usleep(150_000)
  }

  for step in 1...steps {
    let progress = Double(step) / Double(steps)
    let eased = progress * progress * (3 - 2 * progress)
    postMouse(dragging ? .leftMouseDragged : .mouseMoved, CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased))
    usleep(12_000)
  }

  usleep(150_000)
  if dragging { postMouse(.leftMouseUp, end) }
}

// Each press of a double or triple click carries its place in the run, which is how apps tell it from separate clicks.
func click(_ at: CGPoint, right: Bool, count: Int64 = 1) {
  move(to: at)

  for press in 1...max(1, count) {
    postMouse(right ? .rightMouseDown : .leftMouseDown, at, right ? .right : .left, clicks: press)
    usleep(60_000)
    postMouse(right ? .rightMouseUp : .leftMouseUp, at, right ? .right : .left, clicks: press)
    if press < count { usleep(80_000) }
  }
}

let modifierKeys: [String: (flag: CGEventFlags, code: CGKeyCode)] = [
  "cmd": (.maskCommand, 55), "shift": (.maskShift, 56), "option": (.maskAlternate, 58), "ctrl": (.maskControl, 59),
]

func postKey(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
  let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
  event?.flags = flags
  event?.post(tap: .cgSessionEventTap)
  usleep(40_000)
}

// Modifiers are pressed and released as real keys: a flag set only on the key's own events
// leaves the system believing the modifier is still down.
func press(_ code: CGKeyCode, modifiers: [String]) throws {
  let held = try modifiers.map { name in
    guard let modifier = modifierKeys[name] else { throw CommandError("unknown modifier '\(name)'; use cmd, shift, option or ctrl") }
    return modifier
  }
  var flags: CGEventFlags = []

  for modifier in held {
    flags.insert(modifier.flag)
    postKey(modifier.code, down: true, flags: flags)
  }

  postKey(code, down: true, flags: flags)
  postKey(code, down: false, flags: flags)

  for modifier in held.reversed() {
    flags.remove(modifier.flag)
    postKey(modifier.code, down: false, flags: flags)
  }
}

func type(_ text: String) {
  for character in text {
    // Return and Tab go as their keys, since apps that read key codes ignore them as Unicode.
    if let code: CGKeyCode = ["\n": 36, "\r\n": 36, "\r": 36, "\t": 48][character] {
      postKey(code, down: true, flags: [])
      postKey(code, down: false, flags: [])
      usleep(20_000)
      continue
    }

    let units = Array(String(character).utf16)

    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: down)
      event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      event?.post(tap: .cgSessionEventTap)
    }

    usleep(20_000)
  }
}

// Negative lines scroll the content down, as a wheel turned toward the user does.
func scroll(at point: CGPoint, lines: Int32) {
  move(to: point)

  for _ in 0..<abs(lines) {
    let event = CGEvent(scrollWheelEvent2Source: eventSource, units: .line, wheelCount: 1, wheel1: lines < 0 ? -1 : 1, wheel2: 0, wheel3: 0)
    event?.location = point
    event?.post(tap: .cgSessionEventTap)
    usleep(15_000)
  }
}

// Reads the pointer back after a move, so a client can tell whether events reach this session.
func pointerCheck(_ point: CGPoint) -> String {
  move(to: point)
  let read = CGEvent(source: nil)?.location ?? CGPoint(x: -1, y: -1)
  return String(format: "requested %.0f,%.0f read %.0f,%.0f", point.x, point.y, read.x, read.y)
}
