import Foundation
import StagehandShared

let usage = """
  usage: stagehand <command> [args]
  X,Y and x,y,w,h are global points; an X,Y must lie on a display
    display                        stage session, permissions, renderer wake and displays
    shot [x,y,w,h] [--1x] [--out FILE]
                                   capture the stage screen (or a region in points on one display) at the
                                   display's scale, or 1x with --1x, to FILE or a temp file; prints the path,
                                   and on stderr how its pixels map to points
    stream [--count N] [--out DIR] save N live frames (default 4) as JPEGs in DIR or a temp folder; prints each path
    move X,Y | glide X,Y X,Y | drag X,Y X,Y | click X,Y [COUNT] | rightclick X,Y [COUNT]
    scroll X,Y LINES               scroll by LINES (-500 to 500) at a point; negative scrolls content down
    pointer X,Y                    move the pointer and print where the session reads it back
    key CODE [cmd shift option ctrl]
    type TEXT
    windows [APP]                  list windows (all regular apps, or one) with their x,y,w,h in points
    place APP x,y,w,h [INDEX]      move and resize an app's window (default: its first)
    activate APP                   bring an app to the front
    open TARGET                    open a URL, file, bundle id or app name (Electron apps get flags that keep them painting)
    run COMMAND...                 run a shell command in the stage GUI session; prints its output
    install APP                    copy an .app into the stage account's ~/Applications and relaunch it
    update                         replace the running agent with the one published by build.sh
    password USER                  store the stage account's password in this account's keychain
    login                          log the stage account in over Screen Sharing and wait for its agent
    logout                         quit every stage app and log the stage account out
    wake                           attach a Screen Sharing viewer so the stage session draws Metal content
  """

func fail(_ message: String, status: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("stagehand: \(message)\n".utf8))
  exit(status)
}

// Apps go to the stage account through the shared folder, which it can read but not this account's home.
func publish(app path: String) -> String {
  let source = URL(fileURLWithPath: path).standardizedFileURL
  guard FileManager.default.fileExists(atPath: source.appendingPathComponent("Contents/Info.plist").path) else { fail("not an app bundle: \(path)") }
  let drop = URL(fileURLWithPath: sharedRoot + "/drop")
  let destination = drop.appendingPathComponent(source.lastPathComponent)

  do {
    try FileManager.default.createDirectory(at: drop, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: destination)
    try FileManager.default.copyItem(at: source, to: destination)
  } catch {
    fail("could not copy \(path) to \(drop.path): \(error.localizedDescription)")
  }

  return destination.path
}

signal(SIGPIPE, SIG_IGN)
var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, !["-h", "--help", "help"].contains(command) else { fail(usage, status: 2) }
args.removeFirst()

func option(_ name: String) -> String? {
  guard let flag = args.firstIndex(of: name) else { return nil }
  guard flag + 1 < args.count else { fail("\(name) needs a value") }
  let value = args[flag + 1]
  args.removeSubrange(flag...flag + 1)
  return value
}

// Session commands talk to Screen Sharing from this account, so they work while the stage account is logged out.
if ["password", "login", "logout", "wake"].contains(command) {
  do {
    switch command {
    case "password":
      guard args.count == 1 else { fail("usage: password USER") }
      try ScreenSharing.storePassword(user: args[0])
    case "login": print(try await Stagehand.login())
    case "logout": print(try await Stagehand.logout())
    default: try await Stagehand.wake()
    }
  } catch {
    fail("\(error)")
  }

  exit(0)
}

// A blank capture is no use, so shots and streams first wake a switched-out session's renderer if the agent says so.
if ["shot", "stream"].contains(command) {
  do {
    if try await Stagehand.wakeIfNeeded() { FileHandle.standardError.write(Data("stagehand: woke the stage renderer\n".utf8)) }
  } catch {
    fail("renderer wake: \(error)")
  }
}

if command == "stream" {
  let count = option("--count").map { Int($0) ?? 0 } ?? 4
  let folder = URL(fileURLWithPath: option("--out") ?? FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-stream-\(Int(Date().timeIntervalSince1970))").path)
  guard count > 0, args.isEmpty else { fail("usage: stream [--count N] [--out DIR]") }
  var saved = 0

  do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for try await frame in Stagehand.stream() {
      saved += 1
      let file = folder.appendingPathComponent(String(format: "frame-%04d.jpg", saved))
      try frame.write(to: file)
      print(file.path)
      if saved == count { break }
    }
  } catch {
    fail("\(error)")
  }

  guard saved == count else { fail("the stream ended after \(saved) of \(count) frames") }
  exit(0)
}

let outFile = command == "shot" ? option("--out") : nil
if command == "run" { args = [args.joined(separator: " ")] }

if command == "install" {
  guard args.count == 1 else { fail("usage: install APP") }
  args = [publish(app: args[0])]
}

let response: Response

do {
  response = try await Stagehand.send(command, args)
} catch {
  fail("\(error)")
}

// Every local account can read the shared folder, so the app's copy goes once the agent has its own.
if command == "install" { try? FileManager.default.removeItem(atPath: args[0]) }

guard response.ok else { fail(response.output) }

if let image = response.image {
  let destination = outFile.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-shot-\(Int(Date().timeIntervalSince1970 * 1000)).png")

  do {
    try image.write(to: destination)
  } catch {
    fail("could not write \(destination.path): \(error.localizedDescription)")
  }

  print(destination.path)
  FileHandle.standardError.write(Data("\(response.output)\n".utf8))
} else if !response.output.isEmpty {
  print(response.output, terminator: response.output.hasSuffix("\n") ? "" : "\n")
}
