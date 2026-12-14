import Foundation
import StagehandShared

// The parts of a command that the CLI and the MCP server share.

// A named account, or the only stage account there is.
func stageUser(_ named: String?) throws -> String {
  let users = Stagehand.users()
  guard !users.isEmpty else { throw StagehandError.refused("no stage account; make one with `stagehand create USER`") }
  if let named, users.contains(named) { return named }
  guard named == nil, users.count == 1 else { throw StagehandError.refused("\(named.map { "\($0) is not a stage account; " } ?? "")name one of the stage accounts: \(users.joined(separator: ", "))") }
  return users[0]
}

func usersReport() async -> String {
  var lines: [String] = []

  for user in Stagehand.users() {
    let loggedIn = (try? await Stagehand.send("display", user: user, timeout: 5))?.ok == true
    lines.append("\(user)\(loggedIn ? " logged in" : "")")
  }

  return lines.joined(separator: "\n")
}

// Sends a command the agent runs and returns its output, throwing what the agent refuses.
func forward(_ command: String, _ args: [String], user: String) async throws -> String {
  var args = args
  if command == "install" { args = [try publish(app: args[0])] }
  // Every local account can read the shared folder, so the app's copy goes once the agent has its own, or the command fails.
  defer { if command == "install" { try? FileManager.default.removeItem(atPath: args[0]) } }
  // A device that reconnects makes every session write its input settings again, so the stage copy stays current.
  // An agent too old to take them gets them on the first command after its update.
  if command != "update" { try await Stagehand.syncInputs(user: user) }
  let response = try await Stagehand.send(command, args, user: user)
  guard response.ok else { throw StagehandError.refused(response.output) }
  return response.output.hasSuffix("\n") ? String(response.output.dropLast()) : response.output
}

// Apps go to the stage account through the shared folder, which it can read but not this account's home.
func publish(app path: String) throws -> String {
  let source = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
  guard FileManager.default.fileExists(atPath: source.appendingPathComponent("Contents/Info.plist").path) else { throw StagehandError.refused("not an app bundle: \(path)") }
  let drop = URL(fileURLWithPath: sharedRoot + "/drop")
  let destination = drop.appendingPathComponent(source.lastPathComponent)

  do {
    try FileManager.default.createDirectory(at: drop, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: destination)
    try FileManager.default.copyItem(at: source, to: destination)
  } catch {
    try? FileManager.default.removeItem(at: destination)
    throw StagehandError.refused("could not copy \(path) to \(drop.path): \(error.localizedDescription)")
  }

  return destination.path
}
