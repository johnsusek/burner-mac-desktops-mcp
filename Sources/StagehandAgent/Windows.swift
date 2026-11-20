import AppKit
import ApplicationServices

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
  let numbers = args[1].split(separator: ",").compactMap { Double($0) }
  guard numbers.count == 4 else { throw CommandError("expected x,y,w,h but got '\(args[1])'") }
  let index = args.count == 3 ? Int(args[2]) ?? -1 : 0
  let windows = axWindows(try runningApp(args[0]))
  guard windows.indices.contains(index) else { throw CommandError("\(args[0]) has no window \(args.count == 3 ? args[2] : "0") (it has \(windows.count))") }
  var origin = CGPoint(x: numbers[0], y: numbers[1])
  var size = CGSize(width: numbers[2], height: numbers[3])
  let moved = AXUIElementSetAttributeValue(windows[index], kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
  let resized = AXUIElementSetAttributeValue(windows[index], kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
  guard moved == .success, resized == .success else { throw CommandError("could not place the window (move \(moved.rawValue), resize \(resized.rawValue))") }
}

func activate(_ args: [String]) throws {
  try need(args, 1, "activate APP")
  guard try runningApp(args[0]).activate() else { throw CommandError("\(args[0]) did not activate") }
}
