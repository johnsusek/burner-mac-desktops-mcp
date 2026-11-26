import AppKit
import CoreGraphics
import Foundation
import StagehandShared

struct CommandError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

func need(_ args: [String], _ count: Int, _ usage: String) throws {
  guard args.count == count else { throw CommandError("usage: \(usage)") }
}

func point(_ text: String) throws -> CGPoint {
  let parts = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
  guard parts.count == 2 else { throw CommandError("expected X,Y but got '\(text)'") }
  return CGPoint(x: parts[0], y: parts[1])
}

// Output goes to a file, not a pipe: a background child (`run 'server &'`) keeps a pipe open
// and would block the agent until that child exits.
func runProcess(_ executable: String, _ args: [String]) throws -> (status: Int32, output: String) {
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
  try process.run()
  process.waitUntilExit()
  return (process.terminationStatus, String(decoding: try Data(contentsOf: outputURL), as: UTF8.self))
}

func displayReport() -> String {
  var lines = [
    "user: \(NSUserName())",
    "accessibility (post events): \(CGPreflightPostEventAccess())",
    "screen recording: \(CGPreflightScreenCaptureAccess())",
  ]
  var count: UInt32 = 0
  CGGetActiveDisplayList(0, nil, &count)
  var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
  CGGetActiveDisplayList(count, &displays, &count)
  lines.append("active displays: \(count)")

  for display in displays {
    let bounds = CGDisplayBounds(display)
    let pixelWidth = CGDisplayCopyDisplayMode(display)?.pixelWidth ?? 0
    let scale = bounds.width > 0 ? Double(pixelWidth) / bounds.width : 0
    lines.append("  \(display)\(CGDisplayIsMain(display) != 0 ? " main" : ""): \(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))x\(Int(bounds.height)) pt @\(scale)x")
  }

  return lines.joined(separator: "\n")
}

// The PNG goes back over the socket, so no screenshot of the stage screen is left world-readable in the shared folder.
func shot(_ args: [String]) throws -> Data {
  guard args.count <= 1 else { throw CommandError("usage: shot [x,y,w,h]") }
  let path = FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-shot-\(UUID().uuidString).png")
  defer { try? FileManager.default.removeItem(at: path) }
  let region = args.first.map { ["-R", $0] } ?? []
  let result = try runProcess("/usr/sbin/screencapture", ["-x", "-t", "png"] + region + [path.path])
  guard result.status == 0, let image = try? Data(contentsOf: path) else { throw CommandError("screencapture failed (\(result.status)): \(result.output)") }
  return image
}

func install(_ args: [String]) throws -> String {
  try need(args, 1, "install APP")
  let source = URL(fileURLWithPath: args[0])
  guard let bundleID = Bundle(url: source)?.bundleIdentifier else { throw CommandError("not an app bundle: \(source.path)") }
  let applications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
  let destination = applications.appendingPathComponent(source.lastPathComponent)
  NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }

  for _ in 0..<40 where !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty { usleep(250_000) }

  NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.forceTerminate() }
  try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
  try? FileManager.default.removeItem(at: destination)
  let copy = try runProcess("/usr/bin/ditto", [source.path, destination.path])
  guard copy.status == 0 else { throw CommandError("ditto failed: \(copy.output)") }
  let launch = try runProcess("/usr/bin/open", [destination.path])
  guard launch.status == 0 else { throw CommandError("open failed: \(launch.output)") }
  return destination.path
}

// The published copy must meet this agent's designated requirement (same bundle id and signer):
// anything else would lose the Accessibility and Screen Recording grants, or be someone else's code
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

func handle(_ request: Request) -> Response {
  let args = request.args

  do {
    switch request.command {
    case "display": return Response(ok: true, output: displayReport())
    case "shot": return Response(ok: true, output: "", image: try shot(args))
    case "install": return Response(ok: true, output: try install(args))
    case "update": return Response(ok: true, output: try update())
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
      try need(args, 1, "\(request.command) X,Y")
      click(try point(args[0]), right: request.command == "rightclick")

    case "key":
      guard let code = args.first.flatMap({ CGKeyCode($0) }) else { throw CommandError("usage: key CODE [cmd shift option ctrl]") }
      try press(code, modifiers: Array(args.dropFirst()))

    case "type":
      try need(args, 1, "type TEXT")
      type(args[0])

    case "run":
      try need(args, 1, "run COMMAND")
      let result = try runProcess("/bin/zsh", ["-c", args[0]])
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
