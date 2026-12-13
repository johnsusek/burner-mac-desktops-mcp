import Foundation

// Making, setting up and deleting stage accounts. The root half is account.sh, which runs through sudo in a
// Terminal window so whoever is at the screen types this account's password there.
extension Stagehand {
  // Accounts that own a folder in the shared folder, which only `account.sh setup` makes.
  public static func users() -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: sharedRoot)) ?? []
    return names.filter { (try? FileManager.default.attributesOfItem(atPath: "\(sharedRoot)/\($0)"))?[.ownerAccountName] as? String == $0 }.sorted()
  }

  // A new admin account with a random password, set up and logged in. The password only ever goes to this
  // account's keychain, where account.sh and Screen Sharing logins read it.
  public static func create(user: String) async throws -> String {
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
    _ = try ScreenSharing.password(user: user)
    let inputs = try InputSettings.snapshot()
    try await runAccountScript("setup", user, inputs: inputs)
    // A logged-in account's cfprefsd can keep its old settings over the files account.sh wrote, so login has its
    // agent copy them again.
    recordSync(user, isLoggedIn(user) ? nil : inputs)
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
    guard users().contains(user) else { throw StagehandError.refused("\(user) is not a stage account") }
    if (try? await send("display", user: user, timeout: 5))?.ok == true { _ = try await logout(user: user) }
    try await runAccountScript("delete", user)
    try ScreenSharing.forgetPassword(user: user)
    recordSync(user, nil)
    return "deleted \(user)"
  }

  // Opens a Terminal window where sudo asks for this account's password, and waits for account.sh to finish there.
  // Input settings go to account.sh on stdin.
  static func runAccountScript(_ action: String, _ user: String, inputs: Data? = nil, timeout: TimeInterval = 600) async throws {
    guard user.wholeMatch(of: #/[a-z_][a-z0-9_]{0,30}/#) != nil else { throw StagehandError.refused("not a short account name: \(user)") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-\(UUID().uuidString)")
    let script = folder.appendingPathComponent("account.command")
    let log = folder.appendingPathComponent("log")
    let status = folder.appendingPathComponent("status")
    let input = folder.appendingPathComponent("inputs.plist")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try (inputs ?? Data()).write(to: input)

    try """
      #!/bin/bash
      echo "stagehand: \(action) the stage account \(user)"
      /usr/bin/sudo \(sharedRoot)/account.sh \(action) \(user) < '\(input.path)' 2>&1 | tee '\(log.path)'
      echo "${PIPESTATUS[0]}" > '\(status.path)'
      """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let open = try Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-a", "Terminal", script.path])
    open.waitUntilExit()
    guard open.terminationStatus == 0 else { throw StagehandError.refused("could not open Terminal for sudo") }
    let deadline = Date().addingTimeInterval(timeout)

    while !FileManager.default.fileExists(atPath: status.path) {
      guard Date() < deadline else { throw StagehandError.refused("no one typed the sudo password in Terminal within \(Int(timeout / 60)) minutes") }
      try await Task.sleep(for: .seconds(1))
    }

    let code = (try String(contentsOf: status, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard code == "0" else { throw StagehandError.refused("account.sh \(action) \(user) failed (exit \(code)):\n\((try? String(contentsOf: log, encoding: .utf8)) ?? "")") }
  }
}
