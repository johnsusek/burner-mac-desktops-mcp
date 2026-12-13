import AppKit
import CoreGraphics
import Foundation
import StagehandShared

// Runs async work to completion from one of the agent's plain connection threads.
func blocking<Value>(_ body: @escaping () async throws -> Value) throws -> Value {
  let done = DispatchSemaphore(value: 0)
  nonisolated(unsafe) var result: Result<Value, Error>?
  Task {
    do { result = .success(try await body()) } catch { result = .failure(error) }
    done.signal()
  }
  done.wait()
  return try result!.get()
}

struct CommandError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

func need(_ args: [String], _ count: Int, _ usage: String) throws {
  guard args.count == count else { throw CommandError("usage: \(usage)") }
}

// The window server pins an off-screen point to the screen's edge, so an off-screen point would click there instead of failing.
func point(_ text: String) throws -> CGPoint {
  let values = try numbers(text, 2, "X,Y")
  let point = CGPoint(x: values[0], y: values[1])
  var count: UInt32 = 0
  guard CGGetDisplaysWithPoint(point, 0, nil, &count) == .success, count > 0 else { throw CommandError("\(text) is not on any display; coordinates are points, not screenshot pixels") }
  return point
}

// Output goes to a file, not a pipe: a background child (`run 'server &'`) keeps a pipe open
// and would block the agent until that child exits. Past `timeout` the process's whole group is killed,
// because every command holds the agent's one lock while it runs.
func runProcess(_ executable: String, _ args: [String], timeout: TimeInterval = 600) throws -> (status: Int32, output: String) {
  let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-\(UUID().uuidString).log")
  FileManager.default.createFile(atPath: outputURL.path, contents: nil)
  defer { try? FileManager.default.removeItem(at: outputURL) }
  let output = try FileHandle(forWritingTo: outputURL)
  defer { try? output.close() }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = args
  process.standardOutput = output
  process.standardError = output
  let exited = DispatchSemaphore(value: 0)
  process.terminationHandler = { _ in exited.signal() }
  try process.run()

  // Process starts the child as its own process group's leader, so this reaches what the shell started too.
  if exited.wait(timeout: .now() + timeout) == .timedOut {
    kill(-process.processIdentifier, SIGKILL)
    exited.wait()
    throw CommandError("timed out after \(Int(timeout)) seconds and was killed; start long-running commands in the background with `nohup COMMAND > LOG 2>&1 &`\n\(String(decoding: try Data(contentsOf: outputURL), as: UTF8.self))")
  }

  return (process.terminationStatus, String(decoding: try Data(contentsOf: outputURL), as: UTF8.self))
}

func activeDisplays() -> [CGDirectDisplayID] {
  var count: UInt32 = 0
  CGGetActiveDisplayList(0, nil, &count)
  var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
  CGGetActiveDisplayList(count, &displays, &count)
  return displays
}

func displayReport() -> String {
  let displays = activeDisplays()
  var lines = ["user: \(NSUserName())", "accessibility (post events): \(CGPreflightPostEventAccess())", "active displays: \(displays.count)"]

  for display in displays {
    let bounds = CGDisplayBounds(display)
    let pixelWidth = CGDisplayCopyDisplayMode(display)?.pixelWidth ?? 0
    let scale = bounds.width > 0 ? Double(pixelWidth) / bounds.width : 0
    lines.append("  \(display)\(CGDisplayIsMain(display) != 0 ? " main" : ""): \(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))x\(Int(bounds.height)) pt @\(scale)x")
  }

  return lines.joined(separator: "\n")
}

func install(_ args: [String]) throws -> String {
  try need(args, 1, "install APP")
  // Standardized so a path like Foo.app/Contents/.. can't name the destination ~/Applications/.., which is then deleted.
  let source = URL(fileURLWithPath: args[0]).standardizedFileURL
  guard source.pathExtension == "app", let bundleID = Bundle(url: source)?.bundleIdentifier else { throw CommandError("not an app bundle: \(source.path)") }
  let applications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
  let destination = applications.appendingPathComponent(source.lastPathComponent)
  guard destination.path != source.path else { throw CommandError("\(source.path) is already in ~/Applications") }
  NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }

  for _ in 0..<40 where !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty { usleep(250_000) }

  NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.forceTerminate() }
  try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
  try? FileManager.default.removeItem(at: destination)
  let copy = try runProcess("/usr/bin/ditto", [source.path, destination.path])
  guard copy.status == 0 else { throw CommandError("ditto failed: \(copy.output)") }
  return try blocking { try await launch(destination) }
}

// Chromium stops painting windows it believes are hidden, which is every window while this session is switched out.
let electronFlags = ["--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--disable-features=CalculateNativeWinOcclusion"]

func launch(_ app: URL) async throws -> String {
  let configuration = NSWorkspace.OpenConfiguration()
  let electron = FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
  let running = Bundle(url: app)?.bundleIdentifier.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? false
  if electron { configuration.arguments = electronFlags }
  _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
  guard electron else { return app.path }
  return running ? "\(app.path) (Electron, already running: quit it and open again to add the paint flags)" : "\(app.path) (Electron, paint flags added)"
}

func appURL(_ name: String) -> URL? {
  if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
  if let url = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })?.bundleURL { return url }
  let bundle = name.hasSuffix(".app") ? name : name + ".app"
  let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
  return folders.map { URL(fileURLWithPath: $0).appendingPathComponent(bundle) }.first { FileManager.default.fileExists(atPath: $0.path) }
}

// TARGET is a URL, a path, a bundle id or an app name, tried in that order.
func openTarget(_ args: [String]) async throws -> String {
  try need(args, 1, "open TARGET")
  let target = args[0]
  let path = (target as NSString).expandingTildeInPath
  let exists = FileManager.default.fileExists(atPath: path)

  if !exists, let url = URL(string: target), (url.scheme?.count ?? 0) > 1 {
    _ = try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
    return target
  }

  guard let resolved = exists ? URL(fileURLWithPath: path) : appURL(target) else { throw CommandError("no URL, file or app named '\(target)'") }
  if resolved.pathExtension == "app" { return try await launch(resolved) }
  _ = try await NSWorkspace.shared.open(resolved, configuration: NSWorkspace.OpenConfiguration())
  return resolved.path
}

// The published copy must meet this agent's designated requirement (same bundle id and signer):
// anything else would lose the Accessibility grant, or be someone else's code
// planted in the world-writable shared folder.
func checkSignature(_ candidate: URL) throws {
  var running: SecCode?
  var runningStatic: SecStaticCode?
  var requirement: SecRequirement?
  var staged: SecStaticCode?

  guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
    SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
    SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement) == errSecSuccess,
    SecStaticCodeCreateWithPath(candidate as CFURL, [], &staged) == errSecSuccess, let staged
  else { throw CommandError("could not read the code signatures") }

  let status = SecStaticCodeCheckValidity(staged, SecCSFlags(rawValue: kSecCSStrictValidate), requirement)
  guard status == errSecSuccess else { throw CommandError("\(candidate.path) is not signed like the running agent (OSStatus \(status))") }
}

// Replaces this app with the published copy, then exits so launchd's KeepAlive starts the new one.
func update() throws -> String {
  let installed = Bundle.main.bundleURL
  let staged = installed.deletingLastPathComponent().appendingPathComponent(".StagehandAgent-new.app")
  try? FileManager.default.removeItem(at: staged)
  let copy = try runProcess("/usr/bin/ditto", [sharedRoot + "/StagehandAgent.app", staged.path])
  guard copy.status == 0 else { throw CommandError("ditto failed: \(copy.output)") }
  try checkSignature(staged)
  _ = try FileManager.default.replaceItemAt(installed, withItemAt: staged)
  DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { exit(0) }
  return "updated \(installed.path); restarting"
}

// Quits every app the way the Quit menu does and force-quits whatever is left after 10 seconds (an app showing a
// save dialog, for one). Finder is left to the logout, because force-quitting it only relaunches it.
// Then it sends "really log out" to this session's own loginwindow, picked by pid, which works on a locked screen too.
// Ruled out: `launchctl reboot logout` logged out the console user instead; loginwindow runs with real uid 0, so this
// account can't signal it; the Log Out shortcut goes nowhere while the screen is locked.
func logout() throws -> String {
  let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.finder" }
  apps.forEach { $0.terminate() }
  func running() -> [NSRunningApplication] { apps.filter { kill($0.processIdentifier, 0) == 0 } }

  for _ in 0..<40 where !running().isEmpty { usleep(250_000) }

  let stuck = running()
  stuck.forEach { $0.forceTerminate() }
  // runningApplications lists only this session's apps, so this is never another session's loginwindow.
  guard let loginwindow = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first else { throw CommandError("this session has no loginwindow to log it out") }
  let target = NSAppleEventDescriptor(processIdentifier: loginwindow.processIdentifier)
  let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReallyLogOut), targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))

  DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
    do {
      _ = try event.sendEvent(options: [.noReply], timeout: 10)
    } catch {
      log("logout event failed: \(error)")
    }
  }

  let names = stuck.map { $0.localizedName ?? "pid \($0.processIdentifier)" }
  return "quit \(apps.count) apps\(names.isEmpty ? "" : ", force-quit \(names.joined(separator: ", "))"); logging out \(NSUserName())"
}

func handle(_ request: Request) -> Response {
  let args = request.args

  do {
    switch request.command {
    case "display": return Response(ok: true, output: displayReport())
    case "displays":
      let displays = activeDisplays().map { Display(id: $0, frame: CGDisplayBounds($0), main: CGDisplayIsMain($0) != 0) }
      return Response(ok: true, output: String(decoding: try JSONEncoder().encode(displays), as: UTF8.self))
    case "open": return Response(ok: true, output: try blocking { try await openTarget(args) })
    case "pointer":
      try need(args, 1, "pointer X,Y")
      return Response(ok: true, output: pointerCheck(try point(args[0])))
    case "install": return Response(ok: true, output: try install(args))
    case "update": return Response(ok: true, output: try update())
    case "logout": return Response(ok: true, output: try logout())

    case "inputs":
      guard args.count == 1, let snapshot = Data(base64Encoded: args[0]) else { throw CommandError("usage: inputs BASE64-SNAPSHOT") }
      try InputSettings.apply(snapshot)
    case "windows": return Response(ok: true, output: try windowList(args))
    case "place": try place(args)
    case "activate": try activate(args)

    case "move":
      try need(args, 1, "move X,Y")
      move(to: try point(args[0]))

    case "glide", "drag":
      try need(args, 2, "\(request.command) X,Y X,Y")
      glide(from: try point(args[0]), to: try point(args[1]), dragging: request.command == "drag")

    case "click", "rightclick":
      guard (1...2).contains(args.count), let count = Int64(args.count == 2 ? args[1] : "1"), (1...3).contains(count) else { throw CommandError("usage: \(request.command) X,Y [COUNT 1-3]") }
      click(try point(args[0]), right: request.command == "rightclick", count: count)

    case "key":
      guard let code = args.first.flatMap({ CGKeyCode($0) }) else { throw CommandError("usage: key CODE [cmd shift option ctrl]") }
      try press(code, modifiers: Array(args.dropFirst()))

    case "scroll":
      guard args.count == 2, let lines = Int32(args[1]), (-500...500).contains(lines) else { throw CommandError("usage: scroll X,Y LINES (-500 to 500)") }
      scroll(at: try point(args[0]), lines: lines)

    case "type":
      try need(args, 1, "type TEXT")
      type(args[0])

    case "run":
      try need(args, 1, "run COMMAND")
      let result = try runProcess("/bin/zsh", ["-c", args[0]], timeout: 60)
      return Response(ok: result.status == 0, output: result.status == 0 ? result.output : "exit \(result.status)\n\(result.output)")

    default:
      throw CommandError("unknown command '\(request.command)'")
    }

    return Response(ok: true, output: "")
  } catch let error as CommandError {
    return Response(ok: false, output: error.message)
  } catch {
    return Response(ok: false, output: "\(error)")
  }
}
