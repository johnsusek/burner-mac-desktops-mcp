import Foundation

// Logging the stage account in and out, which needs no one at the stage screen.
extension Stagehand {
  // Logs the stage account in over Screen Sharing, which creates its GUI session without fast user switching,
  // and returns once the agent there answers. The viewer pulls one small frame and detaches.
  public static func login(user: String, timeout: TimeInterval = 60) async throws -> String {
    if (try? await send("display", user: user, timeout: 5))?.ok == true {
      try await syncInputs(user: user)
      return "already logged in"
    }

    // The login writes the account's saved input settings to the shared devices, so an old copy would undo changes made since.
    guard syncedDigest(user) == InputSettings.digest(try InputSettings.snapshot()) else { throw StagehandError.refused("your keyboard, mouse or trackpad settings changed since \(user) got its copy, and its login would put the old ones back on your devices; run `stagehand setup \(user)` first") }
    let password = try ScreenSharing.password(user: user)
    _ = try await offThread { try ScreenSharing.attach(user: user, password: password).capture(x: 0, y: 0, width: 64, height: 64) }
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if (try? await send("display", user: user, timeout: 5))?.ok == true {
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
    if setupAssistant.terminationStatus == 0 { throw StagehandError.screenSharing("logged in \(user), but Setup Assistant is waiting in that session, so the agent hasn't started") }
    throw StagehandError.screenSharing("logged in \(user), but the agent did not answer within \(Int(timeout)) seconds; see ~/Library/Logs/stagehand-agent.log in that account")
  }

  // Has the agent quit every app and log the stage account out, then waits for the agent to go away.
  public static func logout(user: String, timeout: TimeInterval = 60) async throws -> String {
    let response = try await send("logout", user: user)
    guard response.ok else { throw StagehandError.refused(response.output) }
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      do {
        _ = try await send("display", user: user, timeout: 2)
      } catch StagehandError.noAgent {
        return response.output
      } catch {}

      try await Task.sleep(for: .seconds(1))
    }

    throw StagehandError.refused("\(response.output)\nthe agent was still running \(Int(timeout)) seconds later; see ~/Library/Logs/stagehand-agent.log in the stage account")
  }

  static func offThread<Value>(_ body: @escaping () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async { continuation.resume(with: Result { try body() }) }
    }
  }
}
