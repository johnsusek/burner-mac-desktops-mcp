import CoreGraphics
import Foundation
import BurnerCore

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

func handle(_ request: Request) async -> Response {
  let args = request.args

  do {
    switch request.command {
    case "display": return Response(ok: true, output: displayReport())
    // The client compares this with the published agent's and updates an agent that differs.
    case "build": return Response(ok: true, output: Bundle.main.object(forInfoDictionaryKey: "BurnerAgentBuild") as? String ?? "")
    case "displays":
      let displays = activeDisplays().map { Display(id: $0, frame: CGDisplayBounds($0), main: CGDisplayIsMain($0) != 0) }
      return Response(ok: true, output: String(decoding: try JSONEncoder().encode(displays), as: UTF8.self))
    case "open": return Response(ok: true, output: try await openTarget(args))
    case "pointer":
      try need(args, 1, "pointer X,Y")
      return Response(ok: true, output: pointerCheck(try point(args[0])))
    case "install": return Response(ok: true, output: try await install(args))
    case "update": return Response(ok: true, output: try await update())
    case "logout": return Response(ok: true, output: try await logout())

    case "inputs":
      guard args.count == 1, let snapshot = Data(base64Encoded: args[0]) else { throw CommandError("usage: inputs BASE64-SNAPSHOT") }
      try InputSettings.apply(snapshot)
    case "windows": return Response(ok: true, output: try windowList(args))
    case "elements": return Response(ok: true, output: try await elementTree(args))
    case "press": return Response(ok: true, output: try pressElement(args))
    case "place": try place(args)
    case "desktop": return Response(ok: true, output: try await bareDesktop())
    case "quiet": return Response(ok: true, output: try await turnOnDoNotDisturb())
    case "close":
      try need(args, 0, "close")
      return Response(ok: true, output: closeWindows())
    case "activate": try activate(args)
    case "dismiss":
      try need(args, 0, "dismiss")
      return Response(ok: true, output: String(try await dismissNotices()))

    case "move":
      try need(args, 1, "move X,Y")
      move(to: try point(args[0]))

    case "glide", "drag":
      try need(args, 2, "\(request.command) X,Y X,Y")
      glide(from: try point(args[0]), to: try point(args[1]), dragging: request.command == "drag")

    case "click", "rightclick":
      guard (1...2).contains(args.count), let count = args.count == 2 ? Int(args[1]) : CommandLimits.defaultClickCount, CommandLimits.clickCount.contains(count) else { throw CommandError("usage: \(request.command) X,Y [COUNT \(CommandLimits.clickCount.lowerBound)-\(CommandLimits.clickCount.upperBound)]") }
      click(try point(args[0]), right: request.command == "rightclick", count: Int64(count))

    case "key":
      guard let name = args.first else { throw CommandError("usage: key KEY [cmd shift option ctrl]") }
      let stroke = try await keyStroke(name, modifiers: Array(args.dropFirst()))
      try press(stroke.code, modifiers: stroke.modifiers)

    case "scroll":
      guard args.count == 2, let lines = Int(args[1]), CommandLimits.scrollLines.contains(lines) else { throw CommandError("usage: scroll X,Y LINES (\(CommandLimits.scrollLines.lowerBound) to \(CommandLimits.scrollLines.upperBound))") }
      scroll(at: try point(args[0]), lines: Int32(lines))

    case "type":
      try need(args, 1, "type TEXT")
      type(args[0])

    case "run":
      try need(args, 1, "run COMMAND")
      let path = "/opt/homebrew/bin:" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
      let result = try await runProcess("/usr/bin/env", ["PATH=\(path)", "/bin/zsh", "-c", args[0]], timeout: 60)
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
