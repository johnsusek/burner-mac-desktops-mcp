import Foundation

// Logging the burner account in and out, which needs no one at the burner screen.
extension Burner {
  package static func hasGUISession(user: String) async -> Bool {
    (try? await processExists("loginwindow", user: user)) == true
  }

  package static func isAgentReady(user: String) async -> Bool {
    await readyAgentReport(user: user) != nil
  }

  private static func readyAgentReport(user: String) async -> Response? {
    guard let report = try? await send("display", user: user, timeout: 5), report.ok else { return nil }
    return report
  }

  static func waitForAgent(user: String, timeout: TimeInterval) async throws -> Response? {
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      try Task.checkCancellation()
      if let report = await readyAgentReport(user: user) { return report }
      try await Task.sleep(for: .milliseconds(250))
    }

    return nil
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

  // Logs the burner account in over Screen Sharing, which creates its GUI session without fast user switching,
  // and returns once the agent there answers and the login notices are gone.
  public static func login(user: String, timeout: TimeInterval = 60) async throws -> String {
    let sessionPresent = await hasGUISession(user: user)
    if sessionPresent {
      guard let report = try await waitForAgent(user: user, timeout: timeout) else {
        throw try await agentStartupError(user: user, timeout: timeout, message: "\(user) has a GUI session")
      }

      try await syncInputs(user: user)
      try await requireAccessibility(user: user, report: report)
      return "already logged in, dismissed \(try await dismissNotices(user: user)) notices"
    }

    let display = try await startSession(user: user, timeout: timeout)
    return "logged in \(user), \(display), \(try await settle(user: user, quiet: 8))"
  }

  // Creates the GUI session over Screen Sharing and returns once its agent answers with Accessibility, saying what
  // became of the owner's display settings. The viewer pulls one small frame and detaches.
  static func startSession(user: String, timeout: TimeInterval = 60) async throws -> String {
    // The login writes the account's saved input settings to the shared devices, so an old copy would undo changes made since.
    guard syncedDigest(user) == InputSettings.digest(try InputSettings.snapshot()) else { throw BurnerError.refused("your keyboard, mouse or trackpad settings changed since \(user) got its copy, and its login would put the old ones back on your devices; run `burner setup \(user)` first") }
    let display = Result { try DisplaySettings.read() }
    // loginwindow makes the account the console user before it starts the account's agents, and the brightness daemon
    // loads that account's display profile within milliseconds, seconds before the agent answers, so the owner's
    // settings go into that profile as soon as it shows up.
    let holding = Task { try await display.get().hold() }
    let password = try ScreenSharing.password(user: user)
    let report: Response?

    do {
      _ = try await offThread { try ScreenSharing.attach(user: user, password: password).capture(x: 0, y: 0, width: 64, height: 64) }
      report = try await waitForAgent(user: user, timeout: timeout)
    } catch {
      holding.cancel()
      throw error
    }

    holding.cancel()
    _ = await holding.result
    var kept = "kept Night Shift, True Tone and auto-brightness"

    do {
      try display.get().restore()
    } catch {
      kept = "could not keep Night Shift, True Tone and auto-brightness (\(error))"
    }

    guard let report else { throw try await agentStartupError(user: user, timeout: timeout, message: "logged in \(user)") }
    try await requireAccessibility(user: user, report: report)
    return kept
  }

  // The System Settings notices keep arriving for a while after login, so this sweeps for up to 30 seconds, stopping
  // once `quiet` seconds pass without one. Then it closes the welcome windows login items show on every login
  // until someone finishes their onboarding.
  static func settle(user: String, quiet: TimeInterval) async throws -> String {
    let dismissed = try await dismissNotices(user: user, duration: 30, quiet: quiet)
    let response = try await send("close", [], user: user)
    guard response.ok else { throw BurnerError.refused(response.output) }
    return "dismissed \(dismissed) notices, \(response.output)"
  }

  private static func agentStartupError(user: String, timeout: TimeInterval, message: String) async throws -> BurnerError {
    if try await processExists("Setup Assistant", user: user) {
      return .screenSharing("\(message), but Setup Assistant is waiting in that session, so the agent hasn't started")
    }

    return .screenSharing("\(message), but the agent did not answer within \(Int(timeout)) seconds; see ~/Library/Logs/burner-agent.log in that account")
  }

  // Without Accessibility, macOS drops every event the agent posts. The grant is stored for the whole Mac, so one
  // approval covers every burner account, but an agent keeps reading the grant it started with, so it restarts once.
  static func requireAccessibility(user: String, report: Response) async throws {
    let missing = "accessibility (post events): false"
    guard report.output.contains(missing) else { return }
    let restarted = try await updateAgent(user: user)
    guard restarted.output.contains(missing) else { return }
    throw BurnerError.refused("BurnerAgent can't click or type in \(user) until the person turns it on in System Settings > Privacy & Security > Accessibility, from their own account (add \(ownerFiles)/BurnerAgent.app if it isn't listed). That grant covers every burner account. Then call login again to clear the notices.")
  }

  // Has the agent replace itself with the published one, and returns the new one's `display` report.
  package static func updateAgent(user: String) async throws -> Response {
    let update = try await send("update", user: user)
    guard update.ok else { throw BurnerError.refused(update.output) }
    // The old agent lets the update response go out before it exits.
    try await Task.sleep(for: .seconds(1))
    guard let restarted = try await waitForAgent(user: user, timeout: 30) else {
      throw BurnerError.refused("\(user)'s agent did not come back after a restart; see ~/Library/Logs/burner-agent.log in that account")
    }

    return restarted
  }

  // Has the agent quit every app and log the burner account out, then waits for its loginwindow to go away, which
  // outlives the agent by a few seconds; a login before then would find the dying session and wait on it.
  public static func logout(user: String, timeout: TimeInterval = 60) async throws -> String {
    let response = try await send("logout", user: user)
    guard response.ok else { throw BurnerError.refused(response.output) }
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if await !hasGUISession(user: user) { return response.output }
      try await Task.sleep(for: .milliseconds(250))
    }

    throw BurnerError.refused("\(response.output)\nthe session was still there \(Int(timeout)) seconds later; see ~/Library/Logs/burner-agent.log in the burner account")
  }

  static func offThread<Value>(_ body: @escaping () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async { continuation.resume(with: Result { try body() }) }
    }
  }
}
