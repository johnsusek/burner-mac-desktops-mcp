import AppKit
import ApplicationServices

// Closes every notice NotificationCenter shows, through the "Clear All" or "Close" action each banner and stack
// carries in Accessibility. A stack shows its next notice as one goes, so this repeats until none is left.
// Returns how many actions it performed.
func dismissNotices() async throws -> Int {
  guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else { throw CommandError("NotificationCenter is not running") }
  let app = AXUIElementCreateApplication(center.processIdentifier)
  var dismissed = 0

  for _ in 0..<30 {
    let targets = noticeActions(app, depth: 0)
    if targets.isEmpty { return dismissed }

    for target in targets where AXUIElementPerformAction(target.element, target.action as CFString) == .success {
      dismissed += 1
    }

    try await Task.sleep(for: .milliseconds(300))
  }

  throw CommandError("notices were still showing after 30 rounds")
}

// The actions are custom ones, named like "Name:Close\nTarget:0x0\nSelector:(null)", so they are matched by description.
func noticeActions(_ element: AXUIElement, depth: Int) -> [(element: AXUIElement, action: String)] {
  var names: CFArray?
  AXUIElementCopyActionNames(element, &names)
  let actions = (names as? [String] ?? []).map { name in
    var description: CFString?
    AXUIElementCopyActionDescription(element, name as CFString, &description)
    return (name: name, description: description as String? ?? "")
  }

  if let action = actions.first(where: { $0.description == "Clear All" }) ?? actions.first(where: { $0.description == "Close" }) { return [(element, action.name)] }
  guard depth < 12 else { return [] }
  let children: [AXUIElement] = axValue(element, kAXChildrenAttribute) ?? []
  return children.flatMap { noticeActions($0, depth: depth + 1) }
}
