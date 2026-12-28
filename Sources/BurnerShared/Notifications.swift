import Foundation

// Burner accounts keep Do Not Disturb on, which holds back ordinary notifications. System Settings notices (background
// items, added extensions, blocked data access) show through it and stay until dismissed, so the agent closes them.
extension Burner {
  // Has the agent close every notice on screen. With a `duration`, it keeps checking every second for that many
  // seconds, or until `quiet` seconds pass with no notice. Returns how many notices and stacks went.
  public static func dismissNotices(user: String, duration: TimeInterval = 0, quiet: TimeInterval = .infinity) async throws -> Int {
    let start = Date()
    var lastNotice = start
    var dismissed = 0

    repeat {
      let response = try await send("dismiss", user: user)
      guard response.ok, let count = Int(response.output) else { throw BurnerError.refused(response.output) }
      dismissed += count
      if count > 0 { lastNotice = Date() }
      if Date().timeIntervalSince(start) >= duration || Date().timeIntervalSince(lastNotice) >= quiet { break }
      try await Task.sleep(for: .seconds(1))
    } while true

    return dismissed
  }
}
