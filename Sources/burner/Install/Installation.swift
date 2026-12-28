import BurnerShared
import Foundation

// Puts the two parts of BurnerAgent.app that other accounts need where they need them: account.sh in a folder only
// root can change, and the agent in the shared folder, where burner accounts can copy it.
enum Installation {
  // This program is BurnerAgent.app/Contents/Helpers/burner, usually run through a link on the PATH.
  private static let bundle = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  // Read at launch: an MCP server can outlive the version it came from, and must not publish what replaced it.
  private static let info = bundle.map { plist($0) } ?? [:]
  private static let published = "\(ownerFiles)/BurnerAgent.app"

  static let version = info["CFBundleShortVersionString"] as? String ?? "unbundled"

  // What an agent answers to `build`. bundle.sh derives it from everything the agent is made of.
  static var publishedBuild: String? { plist(URL(fileURLWithPath: published))["BurnerAgentBuild"] as? String }

  // Installs account.sh when it differs from this version's, then the shared folder. sudo asks in the terminal.
  static func installRootScript(for action: String, _ user: String) throws {
    func sudo(_ arguments: String...) throws {
      let status = try Burner.sudo(arguments, to: action, user)
      guard status == 0 else { throw BurnerError.refused("sudo \(arguments.joined(separator: " ")) failed (exit \(status))") }
    }

    let script = try requireBundle().appendingPathComponent("Contents/Resources/account.sh").path
    let installed = Burner.accountScript

    if !FileManager.default.contentsEqual(atPath: script, andPath: installed) {
      let folder = (installed as NSString).deletingLastPathComponent
      try sudo("/usr/bin/install", "-d", "-o", "root", "-g", "wheel", "-m", "755", folder)
      try Burner.requireRootOwned(folder)
      try sudo("/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "755", script, installed)
      // install copies the quarantine flag Homebrew puts on the app, and Gatekeeper can block a script that has it.
      try sudo("/usr/bin/xattr", "-c", installed)
    }

    if owner(sharedRoot) != 0 || owner(ownerFiles) != getuid() {
      try Burner.requireRootOwned(installed)
      try sudo(installed, "prepare")
    }
  }

  // Replaces the published agent when it isn't this version's. Burner accounts take it on their next use.
  static func publish() throws {
    let bundle = try requireBundle()
    guard let build = info["BurnerAgentBuild"] as? String else { throw BurnerError.refused("\(bundle.path) has no BurnerAgentBuild; reinstall burner") }
    guard publishedBuild != build else { return }
    let lock = open("\(ownerFiles)/.publish-lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard lock >= 0 else { throw BurnerError.refused("couldn't open the publish lock in \(ownerFiles): \(String(cString: strerror(errno)))") }
    defer { close(lock) }
    guard flock(lock, LOCK_EX) == 0 else { throw BurnerError.refused("couldn't lock \(ownerFiles): \(String(cString: strerror(errno)))") }
    guard publishedBuild != build else { return }
    let staged = "\(ownerFiles)/.BurnerAgent-new.app"
    if FileManager.default.fileExists(atPath: staged) { try FileManager.default.removeItem(atPath: staged) }
    try run("/usr/bin/ditto", bundle.path, staged)
    // A quarantined agent would wait on a first-launch dialog in a session nobody is watching. ditto keeps the flag
    // on files even with --noqtn.
    try run("/usr/bin/xattr", "-dr", "com.apple.quarantine", staged)
    let replaces = FileManager.default.fileExists(atPath: published)
    guard renamex_np(staged, published, replaces ? UInt32(RENAME_SWAP) : 0) == 0 else { throw BurnerError.refused("could not publish \(published): \(String(cString: strerror(errno)))") }
    if replaces { try FileManager.default.removeItem(atPath: staged) }
  }

  private static func run(_ tool: String, _ arguments: String...) throws {
    let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw BurnerError.refused("\(tool) \(arguments.joined(separator: " ")) failed (exit \(process.terminationStatus))") }
  }

  private static func requireBundle() throws -> URL {
    guard let bundle, bundle.pathExtension == "app" else { throw BurnerError.refused("burner has to run from inside BurnerAgent.app; build it with ./build.sh") }
    return bundle
  }

  private static func plist(_ app: URL) -> [String: Any] {
    let file = app.appendingPathComponent("Contents/Info.plist")
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }

    do {
      return try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any] ?? [:]
    } catch {
      FileHandle.standardError.write(Data("burner: couldn't read \(file.path): \(error)\n".utf8))
      return [:]
    }
  }

  // The uid that owns the item itself, not what a link there points at.
  private static func owner(_ path: String) -> uid_t? {
    var info = stat()
    return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR ? info.st_uid : nil
  }
}
