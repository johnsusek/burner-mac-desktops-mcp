import Foundation
import BurnerShared

// The parts of a command that the CLI and the MCP server share.

// A named account, or the only burner account there is.
func burnerUser(_ named: String?) throws -> String {
  let users = Burner.users()
  guard !users.isEmpty else { throw BurnerError.refused("no burner account; make one with `burner create USER`") }
  if let named, users.contains(named) { return named }
  guard named == nil, users.count == 1 else { throw BurnerError.refused("\(named.map { "\($0) is not a burner account; " } ?? "")name one of the burner accounts: \(users.joined(separator: ", "))") }
  return users[0]
}

func usersReport(machineReadable: Bool = false) async -> String {
  var lines: [String] = []

  for user in Burner.users() {
    async let sessionPresent = Burner.hasGUISession(user: user)
    async let agentReady = Burner.isAgentReady(user: user)
    let (present, ready) = await (sessionPresent, agentReady)
    let claim = Claims.live(user)

    if machineReadable {
      lines.append("\(user)\t\(present ? "present" : "absent")\t\(ready ? "ready" : "unavailable")\t\(claim == nil ? "free" : "claimed")")
      continue
    }

    let use = claim.map { $0.mine ? "held by this session" : "in use by \($0.holder)" } ?? "free"
    lines.append("\(user): \(present ? "logged in" : "logged out"), agent \(ready ? "ready" : "unavailable"), \(use)")
  }

  return lines.joined(separator: "\n")
}

// Sends a command the agent runs and returns its output, throwing what the agent refuses.
func forward(_ command: String, _ args: [String], user: String) async throws -> String {
  var args = args
  if command == "install" { args = [try publish(app: args[0])] }
  if command == "open", let file = homeFile(args[0]) { args = [try publish(file)] }
  let published = args.first.map { $0.hasPrefix(dropFolder + "/") } ?? false
  // Every local account can read the shared folder, so the copy goes once the agent has its own, or the command fails.
  defer { if published { try? FileManager.default.removeItem(atPath: args[0]) } }
  // A device that reconnects makes every session write its input settings again, so the burner copy stays current.
  // An agent too old to take them gets them on the first command after its update.
  if command != "update" { try await Burner.syncInputs(user: user) }
  let response = try await Burner.send(command, args, user: user)
  guard response.ok else { throw BurnerError.refused(response.output) }
  return response.output.hasSuffix("\n") ? String(response.output.dropLast()) : response.output
}

// A file in this account's home, which burner accounts can't read, so `open` sends a copy.
func homeFile(_ target: String) -> URL? {
  guard target.hasPrefix("/") else { return nil }
  let url = URL(fileURLWithPath: target).standardizedFileURL
  guard url.path.hasPrefix(NSHomeDirectory() + "/"), FileManager.default.fileExists(atPath: url.path) else { return nil }
  return url
}

func publish(app path: String) throws -> String {
  let source = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
  guard FileManager.default.fileExists(atPath: source.appendingPathComponent("Contents/Info.plist").path) else { throw BurnerError.refused("not an app bundle: \(path)") }
  return try publish(source)
}

// Files go to the burner account through the shared folder, which it can read but not this account's home.
func publish(_ source: URL) throws -> String {
  let drop = URL(fileURLWithPath: dropFolder)
  let destination = drop.appendingPathComponent(source.lastPathComponent)

  do {
    try FileManager.default.createDirectory(at: drop, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: destination)
    try FileManager.default.copyItem(at: source, to: destination)
  } catch {
    try? FileManager.default.removeItem(at: destination)
    throw BurnerError.refused("could not copy \(source.path) to \(drop.path): \(error.localizedDescription)")
  }

  return destination.path
}
