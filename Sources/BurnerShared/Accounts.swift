import Foundation

// Making, setting up and deleting burner accounts. The root half is account.sh, which runs through sudo in the
// terminal the command runs in, so whoever runs it types this account's password there.
extension Burner {
  // Accounts that own a folder in the shared folder, which only `account.sh setup` makes.
  public static func users() -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: sharedRoot)) ?? []
    return names.filter { (try? FileManager.default.attributesOfItem(atPath: "\(sharedRoot)/\($0)"))?[.ownerAccountName] as? String == $0 }.sorted()
  }

  // A new account with a random password, set up and logged in. The password only ever goes to this
  // account's keychain, where account.sh and Screen Sharing logins read it.
  public static func create(user: String, admin: Bool) async throws -> String {
    // The name goes into a `security -i` command line with the password.
    try requireAccountName(user)
    try requireTerminal("create \(user)")
    guard getpwnam(user) == nil else { throw BurnerError.refused("\(user) already exists") }
    // A new account would log in without Do Not Disturb, which takes the agent's key press.
    guard try await agentHasAccessibility() else { throw BurnerError.refused("turn on BurnerAgent in System Settings > Privacy & Security > Accessibility first (add \(ownerFiles)/BurnerAgent.app if it isn't listed); without it the agent can't click or type in burner accounts") }
    let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    try ScreenSharing.storePassword(user: user, password: String((0..<24).map { _ in alphabet.randomElement()! }))

    let inputs = try InputSettings.snapshot()

    do {
      try await runAccountScript("create", user, admin ? ["--admin"] : [], inputs: inputs)
    } catch {
      try? ScreenSharing.forgetPassword(user: user)
      throw error
    }

    recordSync(user, inputs)
    let display = try await startSession(user: user)
    let quiet = try await send("quiet", user: user)
    guard quiet.ok else { throw BurnerError.refused(quiet.output) }
    let desktop = try await send("desktop", [], user: user, timeout: 180)
    guard desktop.ok else { throw BurnerError.refused(desktop.output) }
    // A first login's notices come later than usual, so its sweep runs the whole window.
    return "logged in \(user), \(display), \(quiet.output), \(desktop.output), \(try await settle(user: user, quiet: .infinity))"
  }

  // The published agent, opened through LaunchServices so the check reads its own grant rather than this process's.
  static func agentHasAccessibility() async throws -> Bool {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent("burner-access-\(UUID().uuidString)")

    defer {
      do { try FileManager.default.removeItem(at: output) } catch { FileHandle.standardError.write(Data("couldn't remove \(output.path): \(error)\n".utf8)) }
    }

    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    check.arguments = ["-n", "-W", "--stdout", output.path, "\(ownerFiles)/BurnerAgent.app", "--args", "--check-access"]
    try check.run()
    try await offThread { check.waitUntilExit() }
    let answer = String(decoding: try Data(contentsOf: output), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard ["true", "false"].contains(answer) else { throw BurnerError.refused("the Accessibility check printed '\(answer)'") }
    return answer == "true"
  }

  // Reinstalls the agent and input settings in an account `create` made.
  public static func setup(user: String) async throws -> String {
    try requireTerminal("setup \(user)")
    _ = try ScreenSharing.password(user: user)
    let inputs = try InputSettings.snapshot()
    try await runAccountScript("setup", user, inputs: inputs)
    let sessionPresent = await hasGUISession(user: user)
    // A running cfprefsd can keep old settings over the files account.sh wrote.
    recordSync(user, sessionPresent ? nil : inputs)
    guard sessionPresent else { return try await login(user: user) }
    guard let report = try await waitForAgent(user: user, timeout: 30) else {
      throw BurnerError.refused("set up \(user), but its new agent did not answer within 30 seconds; see ~/Library/Logs/burner-agent.log in that account")
    }

    try await syncInputs(user: user)
    try await requireAccessibility(user: user, report: report)
    return "already logged in"
  }

  // Logs the account out first, then deletes it with its home folder and forgets its password.
  public static func delete(user: String) async throws -> String {
    try requireTerminal("delete \(user)")
    guard users().contains(user) else { throw BurnerError.refused("\(user) is not a burner account") }
    if await isAgentReady(user: user) { _ = try await logout(user: user) }
    try await runAccountScript("delete", user)
    try ScreenSharing.forgetPassword(user: user)
    recordSync(user, nil)
    return "deleted \(user)"
  }

  package static let accountScript = "/usr/local/libexec/burner/account.sh"

  // Runs account.sh through sudo, which asks for this account's password in the terminal the command runs in. Input
  // settings go to account.sh on stdin.
  static func runAccountScript(_ action: String, _ user: String, _ options: [String] = [], inputs: Data? = nil) async throws {
    try requireAccountName(user)
    try requireRootOwned(accountScript)
    let input = FileManager.default.temporaryDirectory.appendingPathComponent("burner-\(UUID().uuidString).plist")
    try (inputs ?? Data()).write(to: input)
    defer { try? FileManager.default.removeItem(at: input) }
    let status = try await offThread { try sudo([accountScript, action, user] + options, to: action, user, stdin: input.path) }
    guard status == 0 else { throw BurnerError.refused("account.sh \(action) \(user) failed (exit \(status))") }
  }

  // sudo runs whatever is at this path as root, so the script and every folder above it must be root's alone.
  package static func requireRootOwned(_ script: String) throws {
    var path = script

    while true {
      var info = stat()
      guard lstat(path, &info) == 0 else { throw BurnerError.refused("\(path) is missing; `burner create` and `burner setup` install it") }
      guard info.st_uid == 0, info.st_mode & 0o022 == 0 else { throw BurnerError.refused("\(path) must belong to root and be writable only by root") }
      if path == "/" { return }
      path = (path as NSString).deletingLastPathComponent
    }
  }

  public static func requireAccountName(_ user: String) throws {
    guard user.wholeMatch(of: #/[a-z_][a-z0-9_]{0,30}/#) != nil else { throw BurnerError.refused("not a short account name: \(user)") }
  }

  // Runs a command as root. The password prompt names burner and the account command (`create`, `setup` or `delete`)
  // it is for; sudo replaces %p with the account whose password it wants.
  package static func sudo(_ arguments: [String], to action: String, _ user: String, stdin: String = "/dev/null") throws -> Int32 {
    let prompt = "burner needs admin rights to \(action == "setup" ? "set up" : action) \"\(user)\".\nPassword for %p: "
    return try runInTerminal("/usr/bin/sudo", ["-p", prompt] + arguments, stdin: stdin)
  }

  // Process starts its child in a process group of its own, which the terminal treats as background, so a password
  // prompt there echoes what is typed and can't read it. posix_spawn keeps the child in this foreground group.
  private static func runInTerminal(_ path: String, _ arguments: [String], stdin: String) throws -> Int32 {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, stdin, O_RDONLY, 0)
    let argv = ([path] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let error = posix_spawn(&pid, path, &actions, nil, argv, environ)
    guard error == 0 else { throw BurnerError.refused("could not start \(path): \(String(cString: strerror(error)))") }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    return status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
  }

  // sudo reads its password from the controlling terminal, which an MCP server or an agent's shell lacks.
  public static func requireTerminal(_ command: String) throws {
    let terminal = Darwin.open("/dev/tty", O_RDWR)
    guard terminal >= 0 else { throw BurnerError.refused("`burner \(command)` asks for a password, so run it in a terminal") }
    close(terminal)
  }
}
