import BurnerCore
import Foundation

// The brightness daemon keeps Night Shift, True Tone and auto-brightness per account and switches to the profile of
// whichever account logged in last, so a burner login leaves a new account's defaults on the owner's display. A login
// reads the values in effect first and writes them back as soon as they change, into the profile the daemon uses by then.
struct DisplaySettings: Equatable {
  var mode: Int32
  // From hour, from minute, to hour, to minute.
  var schedule: [Int32]
  var strength: Float
  var nightShiftOn: Bool
  // nil where no display has the feature.
  var trueTone: Bool?
  var autoBrightness: Bool?

  private typealias Getter = @convention(c) (NSObject, Selector) -> ObjCBool
  private typealias Reader = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> ObjCBool
  private typealias ScheduleSetter = @convention(c) (NSObject, Selector, UnsafeRawPointer) -> ObjCBool
  private typealias ModeSetter = @convention(c) (NSObject, Selector, Int32) -> ObjCBool
  private typealias StrengthSetter = @convention(c) (NSObject, Selector, Float, ObjCBool) -> ObjCBool
  private typealias FlagSetter = @convention(c) (NSObject, Selector, ObjCBool) -> ObjCBool
  private typealias PropertySetter = @convention(c) (NSObject, Selector, AnyObject, NSString) -> ObjCBool
  private static let autoBrightnessKey = "CBAutoBrightnessEnabled"

  private static func client(_ name: String) throws -> NSObject {
    guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil, let found = NSClassFromString(name) as? NSObject.Type else { throw BurnerError.refused("this macOS has no \(name)") }
    return found.init()
  }

  // CoreBrightness is private and its methods take structs and floats, which perform(_:with:) can't pass, so each is
  // called through its implementation cast to its C signature. They all return whether they worked.
  private static func call<Signature>(_ object: NSObject, _ name: String, _ signature: Signature.Type, _ invoke: (Signature, Selector) -> ObjCBool) throws {
    let selector = NSSelectorFromString(name)
    guard object.responds(to: selector), invoke(unsafeBitCast(object.method(for: selector), to: signature), selector).boolValue else { throw BurnerError.refused("\(type(of: object)) \(name) failed") }
  }

  private static func flag(_ object: NSObject, _ name: String) throws -> Bool {
    let selector = NSSelectorFromString(name)
    guard object.responds(to: selector) else { throw BurnerError.refused("\(type(of: object)) has no \(name)") }
    return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector).boolValue
  }

  private static func property(_ system: NSObject, _ key: String) throws -> Bool? {
    let selector = NSSelectorFromString("copyPropertyForKey:")
    guard system.responds(to: selector) else { throw BurnerError.refused("\(type(of: system)) has no copyPropertyForKey:") }
    return (system.perform(selector, with: key)?.takeRetainedValue() as? NSNumber)?.boolValue
  }

  static func read() throws -> DisplaySettings {
    let blueLight = try client("CBBlueLightClient")
    // getBlueLightStatus: fills 40 bytes: whether Night Shift is on at byte 1, its mode at 4, then the schedule's four numbers from 8.
    let status = UnsafeMutableRawPointer.allocate(byteCount: 40, alignment: 8)
    defer { status.deallocate() }
    var strength: Float = 0
    try call(blueLight, "getBlueLightStatus:", Reader.self) { $0(blueLight, $1, status) }
    try call(blueLight, "getStrength:", Reader.self) { $0(blueLight, $1, &strength) }
    let trueTone = try client("CBTrueToneClient")
    let system = try client("BrightnessSystemClient")
    let hasTrueTone = try flag(trueTone, "supported") && flag(trueTone, "available")
    let hasAutoBrightness = try property(system, "CBAutoBrightnessAvailable") == true

    return DisplaySettings(
      mode: status.load(fromByteOffset: 4, as: Int32.self),
      schedule: (0..<4).map { status.load(fromByteOffset: 8 + $0 * 4, as: Int32.self) },
      strength: strength,
      nightShiftOn: status.load(fromByteOffset: 1, as: UInt8.self) != 0,
      trueTone: hasTrueTone ? try flag(trueTone, "enabled") : nil,
      autoBrightness: hasAutoBrightness ? try property(system, autoBrightnessKey) : nil)
  }

  func write() throws {
    let blueLight = try Self.client("CBBlueLightClient")
    try Self.call(blueLight, "setStrength:commit:", StrengthSetter.self) { $0(blueLight, $1, strength, true) }
    try Self.call(blueLight, "setSchedule:", ScheduleSetter.self) { $0(blueLight, $1, schedule) }
    try Self.call(blueLight, "setMode:", ModeSetter.self) { $0(blueLight, $1, mode) }
    // A schedule turns Night Shift on and off by itself, and setEnabled: on top of it would count as a manual override.
    if try Self.read().nightShiftOn != nightShiftOn { try Self.call(blueLight, "setEnabled:", FlagSetter.self) { $0(blueLight, $1, ObjCBool(nightShiftOn)) } }

    if let trueTone {
      let client = try Self.client("CBTrueToneClient")
      try Self.call(client, "setEnabled:", FlagSetter.self) { $0(client, $1, ObjCBool(trueTone)) }
    }

    if let autoBrightness {
      let system = try Self.client("BrightnessSystemClient")
      try Self.call(system, "setProperty:forKey:", PropertySetter.self) { $0(system, $1, NSNumber(value: autoBrightness), Self.autoBrightnessKey as NSString) }
    }
  }

  // Writes these settings back each time the daemon swaps in another account's, until cancelled.
  func hold() async throws {
    while true {
      if try Self.read() != self { try write() }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  // Writes these settings back unless they are still in effect, and checks that they hold.
  func restore() throws {
    guard try Self.read() != self else { return }
    try write()
    let held = try Self.read()
    guard held == self else { throw BurnerError.refused("wrote \(self) but read back \(held)") }
  }
}
