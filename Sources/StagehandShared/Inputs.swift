import CryptoKit
import Foundation
import IOKit

// Keyboards, mice and trackpads are shared by every session, and each session's systemsettingsagent writes its own
// account's input settings (modifier keys, key repeat, tracking and scrolling) to them when the session starts or a
// device reconnects. Stage accounts hold a copy of the owner's settings, so what they write is what the owner has.
// A snapshot is an XML property list of host ("any" or "current") to domain to key to value.
public enum InputSettings {
  static let globalDomain = kCFPreferencesAnyApplication as String
  static let globalPrefixes = ["com.apple.keyboard.", "com.apple.mouse.", "com.apple.trackpad.", "com.apple.scrollwheel.", "com.apple.swipescrolldirection", "KeyRepeat", "InitialKeyRepeat"]
  static let deviceDomains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad", "com.apple.AppleMultitouchMouse", "com.apple.driver.AppleBluetoothMultitouch.mouse"]
  static let hosts = ["any": kCFPreferencesAnyHost, "current": kCFPreferencesCurrentHost]

  // Only input keys of the global domain are copied; the device domains are copied whole.
  static func isInput(_ key: String, in domain: String) -> Bool { domain != globalDomain || globalPrefixes.contains { key.hasPrefix($0) } }

  static func inputKeys(_ domain: String, _ host: CFString) -> [String] {
    (CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, host) as? [String] ?? []).filter { isInput($0, in: domain) }
  }

  // This account's settings. XML dictionaries are written with sorted keys, so equal settings give equal data.
  public static func snapshot() throws -> Data {
    var snapshot: [String: [String: [String: Any]]] = [:]

    for (name, host) in hosts {
      for domain in [globalDomain] + deviceDomains {
        snapshot[name, default: [:]][domain] = CFPreferencesCopyMultiple(inputKeys(domain, host) as CFArray, domain as CFString, kCFPreferencesCurrentUser, host) as? [String: Any] ?? [:]
      }
    }

    return try PropertyListSerialization.data(fromPropertyList: snapshot, format: .xml, options: 0)
  }

  public static func digest(_ snapshot: Data) -> String { SHA256.hash(data: snapshot).map { String(format: "%02x", $0) }.joined() }

  static func parse(_ snapshot: Data) throws -> [String: [String: [String: Any]]] {
    guard let parsed = try PropertyListSerialization.propertyList(from: snapshot, format: nil) as? [String: [String: [String: Any]]], Set(parsed.keys).isSubset(of: hosts.keys) else { throw StagehandError.refused("unreadable input settings") }
    return parsed
  }

  // Replaces this account's input settings with a snapshot's, through cfprefsd, for an account that is logged in.
  public static func apply(_ snapshot: Data) throws {
    for (name, domains) in try parse(snapshot) {
      let host = hosts[name]!

      for (domain, values) in domains {
        let stale = inputKeys(domain, host).filter { values[$0] == nil }
        CFPreferencesSetMultiple(values as CFDictionary, stale as CFArray, domain as CFString, kCFPreferencesCurrentUser, host)
        guard CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, host) else { throw StagehandError.refused("could not save \(domain)") }
      }
    }
  }

  // Writes a snapshot straight into a logged-out account's preference files, which account.sh does as root before
  // the account's first login, when no cfprefsd of that account is running to go through.
  public static func write(_ snapshot: Data, home: String, owner: String) throws {
    guard let account = getpwnam(owner) else { throw StagehandError.refused("no account \(owner)") }
    let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    defer { IOObjectRelease(entry) }
    guard let uuid = IORegistryEntryCreateCFProperty(entry, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else { throw StagehandError.refused("could not read this Mac's hardware UUID") }

    for (name, domains) in try parse(snapshot) {
      for (domain, values) in domains {
        let file = domain == globalDomain ? ".GlobalPreferences" : domain
        let path = name == "any" ? "\(home)/Library/Preferences/\(file).plist" : "\(home)/Library/Preferences/ByHost/\(file).\(uuid).plist"
        let existing = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil)) as? [String: Any] ?? [:]
        let merged = existing.filter { !isInput($0.key, in: domain) }.merging(values) { $1 }
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.ownerAccountID: account.pointee.pw_uid, .groupOwnerAccountID: account.pointee.pw_gid])
        try PropertyListSerialization.data(fromPropertyList: merged, format: .binary, options: 0).write(to: URL(fileURLWithPath: path))
        guard chown(path, account.pointee.pw_uid, account.pointee.pw_gid) == 0 else { throw StagehandError.refused("chown \(path): \(errnoText())") }
      }
    }
  }
}

extension Stagehand {
  static let record = UserDefaults(suiteName: "net.johnsolo.stagehand")!

  // The digest of the snapshot a stage account last received, kept in this account's preferences.
  static func syncedDigest(_ user: String) -> String? { record.string(forKey: "inputs.\(user)") }

  static func recordSync(_ user: String, _ snapshot: Data?) { record.set(snapshot.map(InputSettings.digest), forKey: "inputs.\(user)") }

  // Gives a logged-in stage account this account's current input settings, when they changed since its last copy.
  public static func syncInputs(user: String) async throws {
    let snapshot = try InputSettings.snapshot()
    guard syncedDigest(user) != InputSettings.digest(snapshot) else { return }
    let response = try await send("inputs", [snapshot.base64EncodedString()], user: user)
    guard response.ok else { throw StagehandError.refused("could not copy input settings to \(user): \(response.output)") }
    recordSync(user, snapshot)
  }
}
