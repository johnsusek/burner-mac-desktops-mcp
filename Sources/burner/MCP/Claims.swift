import BurnerShared
import Foundation

// Which MCP server is using each burner account, so agents in other sessions leave it alone. A claim holds while its
// server process lives and has made a call within the idle limit. The CLI neither makes nor honors claims.
struct Claim: Codable {
  let pid: Int32
  let folder: String
  let used: Date

  var mine: Bool { pid == getpid() }

  var holder: String {
    let minutes = Int(Date().timeIntervalSince(used) / 60)
    let home = NSHomeDirectory()
    let place = folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
    return "another session in \(place), last call \(minutes == 0 ? "under a minute" : "\(minutes) min") ago"
  }
}

enum Claims {
  static let idleMinutes = 15
  private static let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/burner/claims")

  private static func file(_ user: String) -> URL { folder.appendingPathComponent("\(user).json") }

  // The account's claim, unless its server has exited or gone idle.
  static func live(_ user: String) -> Claim? {
    let data: Data

    do {
      data = try Data(contentsOf: file(user))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      FileHandle.standardError.write(Data("burner: couldn't read the claim on \(user): \(error)\n".utf8))
      return nil
    }

    let claim: Claim

    do {
      claim = try JSONDecoder().decode(Claim.self, from: data)
    } catch {
      FileHandle.standardError.write(Data("burner: couldn't read the claim on \(user): \(error)\n".utf8))
      return nil
    }

    guard kill(claim.pid, 0) == 0 || errno == EPERM else { return nil }
    guard Date().timeIntervalSince(claim.used) < Double(idleMinutes * 60) else { return nil }
    return claim
  }

  // Claims the account for this server, or renews its claim, and says whether the claim is new.
  @discardableResult
  static func claim(_ user: String, take: Bool = false) throws -> Bool {
    try locked {
      let current = live(user)
      if let current, !current.mine, !take { throw BurnerError.refused("\(user) is in use by \(current.holder). Use another account from `users`, or call `claim` with take: true if that session has stopped.") }
      let data = try JSONEncoder().encode(Claim(pid: getpid(), folder: FileManager.default.currentDirectoryPath, used: Date()))
      try data.write(to: file(user), options: .atomic)
      return current?.mine != true
    }
  }

  static func release(_ user: String) throws {
    try locked {
      guard live(user)?.mine == true else { throw BurnerError.refused("this session doesn't hold \(user)") }
      try FileManager.default.removeItem(at: file(user))
    }
  }

  static func held() -> String? { Burner.users().first { live($0)?.mine == true } }

  // Two servers claiming at once would each see the account free, so claims change under a file lock.
  private static func locked<Result>(_ body: () throws -> Result) throws -> Result {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let lock = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
    guard lock >= 0 else { throw BurnerError.refused("couldn't open the claims lock: \(String(cString: strerror(errno)))") }
    defer { close(lock) }
    guard flock(lock, LOCK_EX) == 0 else { throw BurnerError.refused("couldn't lock the claims: \(String(cString: strerror(errno)))") }
    return try body()
  }
}

// The named account, else the one this server holds, else the only account, else a free one, logged-in ones first.
func pickUser(_ named: String?) async throws -> String {
  if let named { return try burnerUser(named) }
  if let held = Claims.held() { return held }
  let users = Burner.users()
  if users.count <= 1 { return try burnerUser(nil) }
  let free = users.filter { Claims.live($0) == nil }
  guard !free.isEmpty else { throw BurnerError.refused("every burner account is in use by another session; make another with `burner create USER`, or call `claim` with take: true on one whose session has stopped") }

  for user in free where await Burner.hasGUISession(user: user) {
    return user
  }

  return free[0]
}
