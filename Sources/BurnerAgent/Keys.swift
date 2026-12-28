import BurnerCore
import Carbon

// Turns a key name or a character into its code, with shift added for a character that needs it, such as "?".
func keyStroke(_ name: String, modifiers: [String]) async throws -> (code: CGKeyCode, modifiers: [String]) {
  let key = name == " " ? "space" : name.lowercased()
  if let code = namedKeys.first(where: { $0.key == key })?.value { return (code, modifiers) }
  guard key.count == 1 else { throw CommandError("unknown key '\(name)'; use a character or one of: \(keyNameList)") }

  // Some layouts type other characters while Command is held: Russian types Latin letters, and one Dvorak types QWERTY.
  let states = (modifiers.contains("cmd") ? [cmdKey] : []) + [0, shiftKey]
  // Text Input Sources must be read on the main thread.
  guard let match = try await MainActor.run(body: { try layoutKey(key, states: states) }) else { throw CommandError("no key types '\(name)' on this account's keyboard layout, alone or with shift; use `type` for text") }
  return (match.code, match.state == shiftKey && !modifiers.contains("shift") ? modifiers + ["shift"] : modifiers)
}

private let keypad: ClosedRange<CGKeyCode> = 65...92

private func layoutKey(_ character: String, states: [Int]) throws -> (code: CGKeyCode, state: Int)? {
  guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { throw CommandError("this account's keyboard layout can't be read") }
  let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data

  return layout.withUnsafeBytes { raw in
    guard let table = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }

    for state in states {
      for code in CGKeyCode(0)...127 where !keypad.contains(code) {
        var deadKeys: UInt32 = 0
        var length = 0
        var units = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(table, code, UInt16(kUCKeyActionDown), UInt32(state >> 8), UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, units.count, &length, &units)
        if status == noErr, String(utf16CodeUnits: units, count: length) == character { return (code, state) }
      }
    }

    return nil
  }
}
