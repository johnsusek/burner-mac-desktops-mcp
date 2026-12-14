import Foundation

// Making, setting up and deleting stage accounts. The root half is account.sh, which runs through sudo in the
// terminal the command runs in, so whoever runs it types this account's password there.
extension Stagehand {
  // Accounts that own a folder in the shared folder, which only `account.sh setup` makes.
  public static func users() -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: sharedRoot)) ?? []
    return names.filter { (try? FileManager.default.attributesOfItem(atPath: "\(sharedRoot)/\($0)"))?[.ownerAccountName] as? String == $0 }.sorted()
  }

  // A new admin account with a random password, set up and logged in. The password only ever goes to this
  // account's keychain, where account.sh and Screen Sharing logins read it.
  public static func create(user: String) async throws -> String {
    try requireTerminal("create \(user)")
    guard getpwnam(user) == nil else { throw StagehandError.refused("\(user) already exists") }
    let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    try ScreenSharing.storePassword(user: user, password: String((0..<24).map { _ in alphabet.randomElement()! }))

    let inputs = try InputSettings.snapshot()

    do {
      try await runAccountScript("create", user, inputs: inputs)
    } catch {
      try? ScreenSharing.forgetPassword(user: user)
      throw error
    }

    recordSync(user, inputs)
    let loggedIn = try await login(user: user)
    try await toggleDoNotDisturb(user: user)
    return "\(loggedIn), turned on Do Not Disturb"
  }

  // Installs the agent in an existing account, whose password `stagehand password` has stored.
  public static func setup(user: String) async throws -> String {
    try requireTerminal("setup \(user)")
    _ = try ScreenSharing.password(user: user)
    let inputs = try InputSettings.snapshot()
    try await runAccountScript("setup", user, inputs: inputs)
    let loggedIn = isLoggedIn(user)
    // A logged-in account's cfprefsd can keep its old settings over the files account.sh wrote, so login has its
    // agent copy them again.
    recordSync(user, loggedIn ? nil : inputs)
    guard loggedIn else { return try await login(user: user) }
    // account.sh starts the new agent without waiting for it, and login reads an agent that isn't listening yet as a logged-out account.
    let deadline = Date().addingTimeInterval(30)

    while (try? await send("display", user: user, timeout: 5))?.ok != true {
      guard Date() < deadline else { throw StagehandError.refused("set up \(user), but its new agent did not answer within 30 seconds; see ~/Library/Logs/stagehand-agent.log in that account") }
      try await Task.sleep(for: .seconds(1))
    }

    return try await login(user: user)
  }

  static func isLoggedIn(_ user: String) -> Bool {
    let loginwindow = Process()
    loginwindow.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    loginwindow.arguments = ["-x", "-u", user, "loginwindow"]
    loginwindow.standardOutput = FileHandle.nullDevice
    guard (try? loginwindow.run()) != nil else { return false }
    loginwindow.waitUntilExit()
    return loginwindow.terminationStatus == 0
  }

  // Logs the account out first, then deletes it with its home folder and forgets its password.
  public static func delete(user: String) async throws -> String {
    try requireTerminal("delete \(user)")
    guard users().contains(user) else { throw StagehandError.refused("\(user) is not a stage account") }
    if (try? await send("display", user: user, timeout: 5))?.ok == true { _ = try await logout(user: user) }
    try await runAccountScript("delete", user)
    try ScreenSharing.forgetPassword(user: user)
    recordSync(user, nil)
    return "deleted \(user)"
  }

  // Runs account.sh through sudo, which asks for this account's password in the terminal the command runs in. Input
  // settings go to account.sh on stdin.
  static func runAccountScript(_ action: String, _ user: String, inputs: Data? = nil) async throws {
    guard user.wholeMatch(of: #/[a-z_][a-z0-9_]{0,30}/#) != nil else { throw StagehandError.refused("not a short account name: \(user)") }
    let input = FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-\(UUID().uuidString).plist")
    try (inputs ?? Data()).write(to: input)
    defer { try? FileManager.default.removeItem(at: input) }
    let sudo = Process()
    sudo.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
    sudo.arguments = ["\(sharedRoot)/account.sh", action, user]
    sudo.standardInput = try FileHandle(forReadingFrom: input)
    try sudo.run()
    try await offThread { sudo.waitUntilExit() }
    guard sudo.terminationStatus == 0 else { throw StagehandError.refused("account.sh \(action) \(user) failed (exit \(sudo.terminationStatus))") }
  }

  // sudo and security read passwords from the controlling terminal, which an MCP server or an agent's shell lacks.
  public static func requireTerminal(_ command: String) throws {
    let terminal = Darwin.open("/dev/tty", O_RDWR)
    guard terminal >= 0 else { throw StagehandError.refused("`stagehand \(command)` asks for a password, so run it in a terminal") }
    close(terminal)
  }
}
