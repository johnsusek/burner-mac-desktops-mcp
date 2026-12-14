import Foundation

extension Burner {
  static let record = UserDefaults(suiteName: "net.johnsolo.burner")!

  // The digest of the snapshot a burner account last received, kept in this account's preferences.
  static func syncedDigest(_ user: String) -> String? { record.string(forKey: "inputs.\(user)") }

  static func recordSync(_ user: String, _ snapshot: Data?) { record.set(snapshot.map(InputSettings.digest), forKey: "inputs.\(user)") }

  // Gives a logged-in burner account this account's current input settings, when they changed since its last copy.
  public static func syncInputs(user: String) async throws {
    let snapshot = try InputSettings.snapshot()
    guard syncedDigest(user) != InputSettings.digest(snapshot) else { return }
    let response = try await send("inputs", [snapshot.base64EncodedString()], user: user)
    guard response.ok else { throw BurnerError.refused("could not copy input settings to \(user): \(response.output)") }
    recordSync(user, snapshot)
  }
}
