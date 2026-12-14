import Foundation

// Logging the stage account in and out, which needs no one at the stage screen.
extension Burner {
  // Logs the stage account in over Screen Sharing, which creates its GUI session without fast user switching,
  // and returns once the agent there answers. The viewer pulls one small frame and detaches.
  public static func login(user: String, timeout: TimeInterval = 60) async throws -> String {
    if (try? await send("display", user: user, timeout: 5))?.ok == true {
      try await syncInputs(user: user)
      try await requireAccessibility(user: user)
      return "already logged in"
    }

    // The login writes the account's saved input settings to the shared devices, so an old copy would undo changes made since.
    guard syncedDigest(user) == InputSettings.digest(try InputSettings.snapshot()) else { throw BurnerError.refused("your keyboard, mouse or trackpad settings changed since \(user) got its copy, and its login would put the old ones back on your devices; run `burner setup \(user)` first") }
    let password = try ScreenSharing.password(user: user)
    _ = try await offThread { try ScreenSharing.attach(user: user, password: password).capture(x: 0, y: 0, width: 64, height: 64) }
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if (try? await send("display", user: user, timeout: 5))?.ok == true {
        try await requireAccessibility(user: user)
        // Every login brings back the System Settings notices that Do Not Disturb doesn't hold, over its first seconds.
        try await Task.sleep(for: .seconds(5))
        return "logged in \(user), dismissed \(try await dismissBanners(user: user)) notices"
      }

      try await Task.sleep(for: .seconds(1))
    }

    // LaunchAgents start only once Setup Assistant is done, so a pane it shows holds the agent back.
    let setupAssistant = Process()
    setupAssistant.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    setupAssistant.arguments = ["-u", user, "-x", "Setup Assistant"]
    setupAssistant.standardOutput = FileHandle.nullDevice
    try setupAssistant.run()
    setupAssistant.waitUntilExit()
    if setupAssistant.terminationStatus == 0 { throw BurnerError.screenSharing("logged in \(user), but Setup Assistant is waiting in that session, so the agent hasn't started") }
    throw BurnerError.screenSharing("logged in \(user), but the agent did not answer within \(Int(timeout)) seconds; see ~/Library/Logs/burner-agent.log in that account")
  }

  // Without Accessibility, macOS drops every event the agent posts. The grant is stored for the whole Mac, so one
  // approval covers every stage account, but an agent keeps reading the grant it started with, so it restarts once.
  static func requireAccessibility(user: String) async throws {
    let missing = "accessibility (post events): false"
    guard try await send("display", user: user, timeout: 5).output.contains(missing) else { return }
    _ = try await send("update", user: user)
    let deadline = Date().addingTimeInterval(30)
    var report = try? await send("display", user: user, timeout: 5)

    while report?.ok != true {
      guard Date() < deadline else { throw BurnerError.refused("\(user)'s agent did not come back after a restart; see ~/Library/Logs/burner-agent.log in that account") }
      try await Task.sleep(for: .seconds(1))
      report = try? await send("display", user: user, timeout: 5)
    }

    guard report?.output.contains(missing) == true else { return }
    throw BurnerError.refused("BurnerAgent can't click or type in \(user) until the person turns it on in System Settings > Privacy & Security > Accessibility, from their own account (add \(sharedRoot)/BurnerAgent.app if it isn't listed). That grant covers every stage account. Then call login again to clear the notices.")
  }

  // Has the agent quit every app and log the stage account out, then waits for the agent to go away.
  public static func logout(user: String, timeout: TimeInterval = 60) async throws -> String {
    let response = try await send("logout", user: user)
    guard response.ok else { throw BurnerError.refused(response.output) }
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      do {
        _ = try await send("display", user: user, timeout: 2)
      } catch BurnerError.noAgent {
        return response.output
      } catch {}

      try await Task.sleep(for: .seconds(1))
    }

    throw BurnerError.refused("\(response.output)\nthe agent was still running \(Int(timeout)) seconds later; see ~/Library/Logs/burner-agent.log in the stage account")
  }

  static func offThread<Value>(_ body: @escaping () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async { continuation.resume(with: Result { try body() }) }
    }
  }
}
