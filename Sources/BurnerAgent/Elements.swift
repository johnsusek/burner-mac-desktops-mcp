import AppKit
import ApplicationServices
import BurnerCore

// What one Accessibility message returns about an element. Reading every attribute at once keeps a large tree fast.
private struct Element {
  static let attributes = [
    kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute,
    kAXValueAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute, kAXPositionAttribute, kAXSizeAttribute,
    kAXChildrenAttribute, kAXVisibleRowsAttribute, kAXHeaderAttribute,
  ]

  let reference: AXUIElement
  private let values: [String: AnyObject]

  init?(_ reference: AXUIElement) {
    var copied: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(reference, Self.attributes as CFArray, AXCopyMultipleAttributeOptions(), &copied) == .success, let list = copied as? [AnyObject], list.count == Self.attributes.count else { return nil }
    self.reference = reference
    values = Dictionary(uniqueKeysWithValues: zip(Self.attributes, list))
  }

  var role: String { values[kAXRoleAttribute] as? String ?? "" }
  var subrole: String { values[kAXSubroleAttribute] as? String ?? "" }
  var enabled: Bool { values[kAXEnabledAttribute] as? Bool ?? true }
  var focused: Bool { values[kAXFocusedAttribute] as? Bool ?? false }
  var selected: Bool { values[kAXSelectedAttribute] as? Bool ?? false }
  var isSecure: Bool { subrole == kAXSecureTextFieldSubrole as String }
  var kind: String { String((["", "AXUnknown"].contains(subrole) ? role : subrole).trimmingPrefix("AX")) }

  var label: String {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute].lazy.compactMap { values[$0] as? String }.first { !$0.isEmpty } ?? ""
  }

  var value: String {
    if isSecure { return "" }
    return values[kAXValueAttribute] as? String ?? (values[kAXValueAttribute] as? NSNumber)?.stringValue ?? ""
  }

  var frame: CGRect {
    var origin = CGPoint.zero
    var size = CGSize.zero
    if let position = axGeometry(kAXPositionAttribute) { AXValueGetValue(position, .cgPoint, &origin) }
    if let extent = axGeometry(kAXSizeAttribute) { AXValueGetValue(extent, .cgSize, &size) }
    return CGRect(origin: origin, size: size)
  }

  // A table lists only the rows on screen. What is inside a password field could spell out its text.
  var children: [AXUIElement] {
    if isSecure { return [] }
    let children = values[kAXChildrenAttribute] as? [AXUIElement] ?? []
    guard let rows = values[kAXVisibleRowsAttribute] as? [AXUIElement], !rows.isEmpty else { return children }
    guard let header = values[kAXHeaderAttribute], CFGetTypeID(header) == AXUIElementGetTypeID() else { return rows }
    return [header as! AXUIElement] + rows
  }

  // Scroll bars, ruler marks and separators are left out, and so are closed menus, which have no height and hold hundreds of items.
  var isNoise: Bool {
    if ["AXScrollBar", "AXRuler"].contains(role) { return true }
    if role == kAXMenuItemRole as String { return label.isEmpty && !enabled }
    return ["AXMenu", "AXRow"].contains(role) && frame.height == 0
  }

  // A container or text that adds nothing to the element around it is left out, and its children take its place.
  func isBare(inside outer: String) -> Bool {
    if role == kAXStaticTextRole as String {
      let text = value.unicodeScalars.allSatisfy { $0.properties.generalCategory == .privateUse } ? label : value
      return text.isEmpty || text == outer
    }

    return ["AXGroup", "AXUnknown", "AXSplitGroup", "AXScrollArea", "AXLayoutArea", "AXCell", "AXColumn"].contains(role) && (label.isEmpty || label == outer) && value.isEmpty && !selected
  }

  private func axGeometry(_ attribute: String) -> AXValue? {
    guard let value = values[attribute], CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    return (value as! AXValue)
  }
}

private struct Listed {
  let reference: AXUIElement
  let kind: String
  let label: String
}

private let maximumElements = 500
private let maximumDepth = 60
private let maximumTime: TimeInterval = 15
private let maximumText = 200

// Refs keep counting from one list to the next, so a ref from an older list names nothing. The random start keeps a
// restarted agent from handing out the numbers it gave before.
private var nextRef = Int.random(in: 1...999) * 1000
private var listed: [Int: Listed] = [:]
private var askedForTree: Set<pid_t> = []
private let treePoll = Duration.milliseconds(500)

func elementTree(_ args: [String]) async throws -> String {
  guard args.count <= 1 else { throw CommandError("usage: elements [APP]") }
  guard let app = try args.first.map(runningApp) ?? NSWorkspace.shared.frontmostApplication else { throw CommandError("no app is in front; name one") }
  let root = AXUIElementCreateApplication(app.processIdentifier)
  let name = app.localizedName ?? "?"
  // An app that is still launching or hung is asked for its tree on a later call.
  guard isAnswering(root) else { throw CommandError("\(name) isn't answering Accessibility; it may be launching or busy") }

  // Electron and Safari build a page's tree only once something reads it, a moment later.
  if askedForTree.insert(app.processIdentifier).inserted {
    let electron = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    // One time limit covers every poll, since the client gives up after 90 seconds.
    let deadline = Date().addingTimeInterval(maximumTime)
    let before = list(root, until: deadline).lines.count

    for _ in 1...(electron ? 10 : 2) where before < maximumElements && Date() < deadline {
      try await Task.sleep(for: treePoll)
      if list(root, until: deadline).lines.count > before { break }
    }

    // The page may still be filling in.
    try await Task.sleep(for: treePoll)
  }

  let walk = list(root, until: Date().addingTimeInterval(maximumTime))
  guard !walk.lines.isEmpty else { throw CommandError("\(name) shows no elements\(walk.cut.map { " (\($0))" } ?? "")") }
  return ([name] + walk.lines + (walk.cut.map { ["cut: \($0)"] } ?? [])).joined(separator: "\n")
}

private func isAnswering(_ element: AXUIElement) -> Bool {
  var role: CFTypeRef?
  return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) != .cannotComplete
}

private func list(_ root: AXUIElement, until deadline: Date) -> Walk {
  var walk = Walk(deadline: deadline)
  listed = [:]
  var tops: [AXUIElement] = axValue(root, kAXChildrenAttribute) ?? []
  if let extras: AXUIElement = axValue(root, kAXExtrasMenuBarAttribute), !tops.contains(where: { CFEqual($0, extras) }) { tops.append(extras) }

  for top in tops { walk.visit(top, depth: 0, indent: 0, inside: "") }

  return walk
}

private struct Walk {
  let deadline: Date
  var lines: [String] = []
  var cut: String?

  // `outer` is the label of the nearest listed element around this one.
  mutating func visit(_ reference: AXUIElement, depth: Int, indent: Int, inside outer: String) {
    guard lines.count < maximumElements else { return cut = "stopped at \(maximumElements) elements" }
    guard Date() < deadline else { return cut = "stopped after \(Int(maximumTime)) seconds" }
    guard depth < maximumDepth else { return cut = "left out elements nested deeper than \(maximumDepth)" }
    guard let element = Element(reference), !element.isNoise else { return }

    let bare = element.isBare(inside: outer)

    if !bare {
      lines.append(String(repeating: "  ", count: indent) + describe(element))
      listed[nextRef] = Listed(reference: reference, kind: element.kind, label: element.label)
      nextRef += 1
    }

    for child in element.children { visit(child, depth: depth + 1, indent: bare ? indent : indent + 1, inside: bare ? outer : element.label) }
  }
}

private func describe(_ element: Element) -> String {
  let frame = element.frame
  var parts = ["[\(nextRef)]", element.kind]
  if !element.label.isEmpty { parts.append(quoted(element.label)) }
  if !element.value.isEmpty, element.value != element.label { parts.append("value=\(quoted(element.value))") }
  if !element.enabled { parts.append("disabled") }
  if element.focused { parts.append("focused") }
  if element.selected { parts.append("selected") }
  parts.append("\(whole(frame.minX)),\(whole(frame.minY)),\(whole(frame.width)),\(whole(frame.height))")
  return parts.joined(separator: " ")
}

// Apps can report infinite or absurd frames, which Int() would crash on.
private func whole(_ value: CGFloat) -> Int { Int(exactly: value.rounded()) ?? 0 }

// Some apps leave a NUL in their text, which makes grep take the whole list for binary.
private func quoted(_ text: String) -> String {
  let line = text.replacingOccurrences(of: "\"", with: "\\\"").components(separatedBy: .newlines).joined(separator: "\\n").replacingOccurrences(of: "\t", with: " ").components(separatedBy: .controlCharacters).joined()
  return "\"\(line.count > maximumText ? "\(line.prefix(maximumText))..." : line)\""
}

// Presses an element, or selects a row or focuses a field, which have no press action.
func pressElement(_ args: [String]) throws -> String {
  guard args.count == 1, let ref = Int(args[0]) else { throw CommandError("usage: press REF") }
  guard let target = listed[ref] else { throw CommandError("no element \(ref) in the last list; call `elements` again") }
  // A press that opens a menu or dialog may not be answered until that closes.
  AXUIElementSetMessagingTimeout(target.reference, 2)
  defer { AXUIElementSetMessagingTimeout(target.reference, 0) }
  guard isAnswering(target.reference) else { throw CommandError("the app isn't answering, so element \(ref) wasn't pressed; try again") }
  // Tables reuse their row views, so an element can come to stand for something else.
  guard let now = Element(target.reference), now.kind == target.kind, now.label == target.label else { throw CommandError("element \(ref) is gone or changed; call `elements` again") }
  let name = "\(target.kind)\(target.label.isEmpty ? "" : " \(quoted(target.label))")"
  guard now.enabled else { throw CommandError("\(name) is disabled") }

  var names: CFArray?
  AXUIElementCopyActionNames(target.reference, &names)
  let actions = names as? [String] ?? []

  if actions.contains(kAXPressAction) {
    let result = AXUIElementPerformAction(target.reference, kAXPressAction as CFString)
    if result == .cannotComplete { return "sent the press to \(name), but the app hasn't answered; it may have opened a menu or dialog" }
    guard result == .success else { throw CommandError("could not press \(name) (\(result.rawValue))") }
    return "pressed \(name)"
  }

  for (attribute, done) in [(kAXSelectedAttribute, "selected"), (kAXFocusedAttribute, "focused")] {
    var settable: DarwinBoolean = false
    guard AXUIElementIsAttributeSettable(target.reference, attribute as CFString, &settable) == .success, settable.boolValue else { continue }
    let result = AXUIElementSetAttributeValue(target.reference, attribute as CFString, kCFBooleanTrue)
    guard result == .success else { throw CommandError("\(name) could not be \(done) (\(result.rawValue))") }
    return "\(done) \(name)"
  }

  throw CommandError("\(name) can't be pressed; try the row, button or link around it, or `click` it")
}
