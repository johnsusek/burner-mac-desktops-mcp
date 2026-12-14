import AppKit
import ApplicationServices
import BurnerCore

// Window listing and placement through Accessibility, which the agent already holds,
// so nothing needs the Automation permission (whose prompts can't be answered while the session is switched out).

func runningApp(_ name: String) throws -> NSRunningApplication {
  let match = NSWorkspace.shared.runningApplications.first { $0.localizedName == name || $0.bundleIdentifier == name }
  guard let match else { throw CommandError("no running app named '\(name)'") }
  return match
}

func axValue<Value>(_ element: AXUIElement, _ attribute: String) -> Value? {
  var value: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
  return value as? Value
}

func axWindows(_ app: NSRunningApplication) -> [AXUIElement] {
  axValue(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) ?? []
}

func frame(_ window: AXUIElement) -> CGRect {
  var origin = CGPoint.zero
  var size = CGSize.zero
  if let value: AXValue = axValue(window, kAXPositionAttribute) { AXValueGetValue(value, .cgPoint, &origin) }
  if let value: AXValue = axValue(window, kAXSizeAttribute) { AXValueGetValue(value, .cgSize, &size) }
  return CGRect(origin: origin, size: size)
}

func windowList(_ args: [String]) throws -> String {
  guard args.count <= 1 else { throw CommandError("usage: windows [APP]") }
  let apps = try args.first.map { [try runningApp($0)] } ?? NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
  var lines: [String] = []

  for app in apps {
    for (index, window) in axWindows(app).enumerated() {
      let rect = frame(window)
      let title: String = axValue(window, kAXTitleAttribute) ?? ""
      lines.append("\(app.localizedName ?? "?") [\(index)] \(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height)) \"\(title)\"")
    }
  }

  return lines.joined(separator: "\n")
}

func place(_ args: [String]) throws {
  guard args.count == 2 || args.count == 3 else { throw CommandError("usage: place APP x,y,w,h [INDEX]") }
  let frame = try rect(args[1])
  let index = args.count == 3 ? Int(args[2]) : CommandLimits.firstWindowIndex
  let windows = axWindows(try runningApp(args[0]))
  guard let index, index >= CommandLimits.firstWindowIndex, index < windows.count else { throw CommandError("\(args[0]) has no window \(args.count == 3 ? args[2] : String(CommandLimits.firstWindowIndex)) (it has \(windows.count))") }
  var origin = frame.origin
  var size = frame.size
  let moved = AXUIElementSetAttributeValue(windows[index], kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
  let resized = AXUIElementSetAttributeValue(windows[index], kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
  guard moved == .success, resized == .success else { throw CommandError("could not place the window (move \(moved.rawValue), resize \(resized.rawValue))") }
}

// Presses every window's close button, in menu-bar apps too, since welcome windows (Raycast's, for one) come from them.
// Apps keep running, so a login item doesn't come back with its welcome window.
func closeWindows() -> String {
  let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited && $0 != NSRunningApplication.current }
  var closed = 0
  var stuck: [String] = []

  for app in apps {
    for window in axWindows(app) {
      guard let button: AXUIElement = axValue(window, kAXCloseButtonAttribute) else { continue }

      if AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
        closed += 1
      } else {
        stuck.append(app.localizedName ?? "?")
      }
    }
  }

  return "closed \(closed) windows" + (stuck.isEmpty ? "" : "; could not close windows of \(Set(stuck).sorted().joined(separator: ", "))")
}

func activate(_ args: [String]) throws {
  try need(args, 1, "activate APP")
  guard try runningApp(args[0]).activate() else { throw CommandError("\(args[0]) did not activate") }
}

