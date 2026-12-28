import AppKit
import ApplicationServices

// Turns Do Not Disturb on with the shortcut account.sh binds, which toggles it. Its state is read from the menu bar,
// which holds a Focus item only while it is on. A session that has just logged in can miss the shortcut, so this
// presses it again until the item shows.
func turnOnDoNotDisturb() async throws -> String {
  if focusItemShows() { return "Do Not Disturb was on" }

  for _ in 0..<6 {
    let stroke = try await keyStroke("d", modifiers: ["ctrl", "option", "cmd"])
    try press(stroke.code, modifiers: stroke.modifiers)

    for _ in 0..<10 {
      try await Task.sleep(for: .milliseconds(500))
      if focusItemShows() { return "turned on Do Not Disturb" }
    }
  }

  throw CommandError("Do Not Disturb didn't turn on after 6 presses of its shortcut")
}

// MenuBarAgent holds the system's menu bar items, and Control Center does on macOS versions without it.
private func focusItemShows() -> Bool {
  ["com.apple.MenuBarAgent", "com.apple.controlcenter"].flatMap(NSRunningApplication.runningApplications).contains { app in
    let root = AXUIElementCreateApplication(app.processIdentifier)
    let children: [AXUIElement] = axValue(root, kAXChildrenAttribute) ?? []
    let extras: AXUIElement? = axValue(root, kAXExtrasMenuBarAttribute)
    return (children + (extras.map { [$0] } ?? [])).contains { holdsFocusItem($0, depth: 0) }
  }
}

private func holdsFocusItem(_ element: AXUIElement, depth: Int) -> Bool {
  if let identifier: String = axValue(element, kAXIdentifierAttribute), identifier == "com.apple.menuextra.focusmode" { return true }
  guard depth < 4 else { return false }
  let children: [AXUIElement] = axValue(element, kAXChildrenAttribute) ?? []
  return children.contains { holdsFocusItem($0, depth: depth + 1) }
}
