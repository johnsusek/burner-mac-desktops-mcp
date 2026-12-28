import BurnerShared

// Brings an account's agent up to the published build the first time this process uses the account, so an upgrade
// alone restarts no agents. An MCP server claims the account first, so it never restarts one another server holds.
actor AgentUpdates {
  static let shared = AgentUpdates()
  private var checks: [String: Task<Bool, Error>] = [:]

  func refresh(_ user: String) async throws {
    let check = checks[user] ?? Task { try await Self.bringUpToDate(user) }
    checks[user] = check

    do {
      // A logged-out account has no agent to check yet.
      if try await !check.value { checks[user] = nil }
    } catch {
      checks[user] = nil
      throw error
    }
  }

  private static func bringUpToDate(_ user: String) async throws -> Bool {
    guard let published = Installation.publishedBuild else { throw BurnerError.refused("no agent is published in \(ownerFiles); run `burner setup \(user)`") }
    let running: Response

    do {
      running = try await Burner.send("build", user: user)
    } catch BurnerError.noAgent {
      return false
    }

    // An agent from before this command answers with an error.
    if running.ok, running.output == published { return true }

    do {
      _ = try await Burner.updateAgent(user: user)
    } catch {
      throw BurnerError.refused("couldn't update \(user)'s agent: \(error)\nrun `burner setup \(user)` to reinstall it")
    }

    return true
  }
}
