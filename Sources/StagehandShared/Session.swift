import Foundation

// Logging the stage account in and out, and waking its renderer. All three need no one at the stage screen.
extension Stagehand {
  // Logs the stage account in over Screen Sharing, which creates its GUI session without fast user switching,
  // and returns once the agent there answers. The login's own viewer counts as the session's renderer wake.
  public static func login(timeout: TimeInterval = 60) async throws -> String {
    if (try? await send("display", timeout: 5))?.ok == true { return "already logged in" }
    let (user, password) = try ScreenSharing.credentials()
    _ = try await offThread { try ScreenSharing.view(user: user, password: password) }
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      if (try? await send("display", timeout: 5))?.ok == true {
        _ = try await send("woke", ["ok", "ok at \(Date()), viewer attached during login"])
        return "logged in \(user)"
      }

      try await Task.sleep(for: .seconds(1))
    }

    throw StagehandError.screenSharing("logged in \(user), but the agent did not answer within \(Int(timeout)) seconds; see ~/Library/Logs/stagehand-agent.log in that account")
  }

  // Has the agent quit every app and log the stage account out, then waits for the agent to go away.
  public static func logout(timeout: TimeInterval = 60) async throws -> String {
    let response = try await send("logout")
    guard response.ok else { throw StagehandError.refused(response.output) }
    let deadline = Date().addingTimeInterval(timeout)

    while Date() < deadline {
      do {
        _ = try await send("display", timeout: 2)
      } catch StagehandError.noAgent {
        return response.output
      } catch {}

      try await Task.sleep(for: .seconds(1))
    }

    throw StagehandError.refused("\(response.output)\nthe agent was still running \(Int(timeout)) seconds later; see ~/Library/Logs/stagehand-agent.log in the stage account")
  }

  // A switched-out session draws Metal content (web pages, WebKit views) blank until a Screen Sharing viewer has
  // attached to it since it last switched out. The agent tracks whether that has happened; this attaches one when
  // it hasn't. Returns whether it woke the renderer.
  public static func wakeIfNeeded() async throws -> Bool {
    guard try await send("wakestate").output == "needed" else { return false }
    try await wake()
    return true
  }

  // Attaches a viewer for 10 seconds and reports the result to the agent. Screen Sharing may not accept the
  // session right after it switches out, so it tries three times.
  public static func wake() async throws {
    let (user, password) = try ScreenSharing.credentials()
    var failure: Error?

    for attempt in 1...3 {
      do {
        let bytes = try await offThread { try ScreenSharing.view(user: user, password: password) }
        _ = try await send("woke", ["ok", "ok at \(Date()), \(bytes) bytes of frames"])
        return
      } catch {
        failure = error
        if attempt < 3 { try await Task.sleep(for: .seconds(3)) }
      }
    }

    _ = try? await send("woke", ["failed", "failed at \(Date()): \(failure!)"])
    throw failure!
  }

  static func offThread<Value>(_ body: @escaping () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async { continuation.resume(with: Result { try body() }) }
    }
  }
}
