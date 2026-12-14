import Foundation

// Logging the stage account in and out, which needs no one at the stage screen.
extension Burner {
  package static func hasGUISession(user: String) async -> Bool {
    (try? await processExists("loginwindow", user: user)) == true
  }

  package static func isAgentReady(user: String) async -> Bool {
    (try? await send("display", user: user, timeout: 5))?.ok == true
  }

  static func waitForAgent(user: String, timeout: TimeInterval) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      try Task.checkCancellation()
      if await isAgentReady(user: user) { return true }
      try await Task.sleep(for: .seconds(1))
    }

    return false
  }

  private static func processExists(_ name: String, user: String) async throws -> Bool {
    try await offThread {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
      process.arguments = ["-x", "-u", user, name]
      process.standardOutput = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus == 0
    }
  }

  // Logs the stage account in over Screen Sharing, which creates its GUI session without fast user switching,
  // and returns once the agent there answers. The viewer pulls one small frame and detaches.
  public static func login(user: String, timeout: TimeInterval = 60) async throws -> String {
    let sessionPresent = await hasGUISession(user: user)
    if sessionPresent {
      guard try await waitForAgent(user: user, timeout: timeout) else {
        throw try await agentStartupError(user: user, timeout: timeout, message: "\(user) has a GUI session")
      }

      try await syncInputs(user: user)
      return "already logged in"
    }

    // The login writes the account's saved input settings to the shared devices, so an old copy would undo changes made since.
    guard syncedDigest(user) == InputSettings.digest(try InputSettings.snapshot()) else { throw BurnerError.refused("your keyboard, mouse or trackpad settings changed since \(user) got its copy, and its login would put the old ones back on your devices; run `burner setup \(user)` first") }
    let password = try ScreenSharing.password(user: user)
    _ = try await offThread { try ScreenSharing.attach(user: user, password: password).capture(x: 0, y: 0, width: 64, height: 64) }
    guard try await waitForAgent(user: user, timeout: timeout) else {
      throw try await agentStartupError(user: user, timeout: timeout, message: "logged in \(user)")
    }

    // The System Settings notices can arrive over the first few seconds.
    try await Task.sleep(for: .seconds(5))
    return "logged in \(user), dismissed \(try await dismissBanners(user: user)) notices"
  }

  private static func agentStartupError(user: String, timeout: TimeInterval, message: String) async throws -> BurnerError {
    if try await processExists("Setup Assistant", user: user) {
      return .screenSharing("\(message), but Setup Assistant is waiting in that session, so the agent hasn't started")
    }

    return .screenSharing("\(message), but the agent did not answer within \(Int(timeout)) seconds; see ~/Library/Logs/burner-agent.log in that account")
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
