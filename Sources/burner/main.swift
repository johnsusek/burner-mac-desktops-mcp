import func BurnerCore.rect
import Foundation
import BurnerShared

let usage = """
  usage: burner [--user USER] <command> [args]
  --user picks the stage account, and can be left out while there is only one
  X,Y and x,y,w,h are global points; an X,Y must lie on a display
    users [--status]               list GUI session and agent status for each stage account
    create USER                    make a stage account, set it up and log it in (sudo asks in this terminal)
    setup USER                     install the agent in an existing account (sudo asks in this terminal)
    delete USER                    log a stage account out and delete it with its home folder (sudo asks in this terminal)
    password USER                  store an existing account's password in this account's keychain
    display                        stage user, Accessibility grant and displays
    shot [x,y,w,h] [--1x] [--out FILE]
                                   capture the stage screen (or a region in points on one display) at the
                                   display's scale, or 1x with --1x, to FILE or a temp file; prints the path,
                                   and on stderr how its pixels map to points
    stream [--count N] [--out DIR] save N live frames (default 4) as JPEGs in DIR or a temp folder; prints each path
  dismiss                        swipe away the notification banners that Do Not Disturb lets through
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
    login                          log the stage account in over Screen Sharing and wait for its agent
    logout                         quit every stage app and log the stage account out
    mcp                            serve these commands as MCP tools over stdio
  """

func fail(_ message: String, status: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("burner: \(message)\n".utf8))
  exit(status)
}

signal(SIGPIPE, SIG_IGN)
var args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
  guard let flag = args.firstIndex(of: name) else { return nil }
  guard flag + 1 < args.count else { fail("\(name) needs a value") }
  let value = args[flag + 1]
  args.removeSubrange(flag...flag + 1)
  return value
}

// --user goes before the command, so it never takes text meant for `run` or `type`.
let namedUser = args.first == "--user" ? option("--user") : nil
guard let command = args.first, !["-h", "--help", "help"].contains(command) else { fail(usage, status: 2) }
args.removeFirst()

if command == "mcp" {
  guard namedUser == nil, args.isEmpty else { fail("usage: mcp") }

  do {
    try await serveMCP()
  } catch {
    fail("\(error)")
  }

  exit(0)
}

// Account commands name their account; they run as this account and work while the stage account is logged out.
if ["users", "create", "setup", "delete", "password"].contains(command) {
  let admin = command == "create" && args.last == "--admin"
  if admin { args.removeLast() }
  guard command == "users" ? (args.isEmpty || args == ["--status"]) : args.count == 1 else { fail(command == "users" ? "usage: users [--status]" : command == "create" ? "usage: create USER [--admin]" : "usage: \(command) USER") }

  do {
    switch command {
    case "users":
      let report = await usersReport(machineReadable: args == ["--status"])
      if !report.isEmpty { print(report) }
    case "create": print(try await Burner.create(user: args[0], admin: admin))
    case "setup": print(try await Burner.setup(user: args[0]))
    case "delete": print(try await Burner.delete(user: args[0]))
    default: try ScreenSharing.storePassword(user: args[0])
    }
  } catch {
    fail("\(error)")
  }

  exit(0)
}

let user: String

do {
  user = try stageUser(namedUser)
} catch {
  fail("\(error)")
}

// Session commands talk to Screen Sharing from this account, so they work while the stage account is logged out.
if ["login", "logout"].contains(command) {
  do {
    print(command == "login" ? try await Burner.login(user: user) : try await Burner.logout(user: user))
  } catch {
    fail("\(error)")
  }

  exit(0)
}

// Captures come over Screen Sharing from this account; the agent only reports where the displays are.
if command == "shot" {
  let outFile = option("--out")
  let onePixelPerPoint = args.contains("--1x")
  args.removeAll { $0 == "--1x" }
  guard args.count <= 1 else { fail("usage: shot [x,y,w,h] [--1x] [--out FILE]") }
  let destination = outFile.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("burner-shot-\(Int(Date().timeIntervalSince1970 * 1000)).png")

  do {
    let (png, mapping) = try await Burner.shot(user: user, region: try args.first.map(rect), scale: onePixelPerPoint ? 1 : nil)
    try png.write(to: destination)
    print(destination.path)
    FileHandle.standardError.write(Data("\(mapping)\n".utf8))
  } catch {
    fail("\(error)")
  }

  exit(0)
}

if command == "dismiss" {
  guard args.isEmpty else { fail("usage: dismiss") }

  do {
    print("dismissed \(try await Burner.dismissBanners(user: user)) banners")
  } catch {
    fail("\(error)")
  }

  exit(0)
}

if command == "stream" {
  let count = option("--count").map { Int($0) ?? 0 } ?? 4
  let folder = URL(fileURLWithPath: option("--out") ?? FileManager.default.temporaryDirectory.appendingPathComponent("burner-stream-\(Int(Date().timeIntervalSince1970))").path)
  guard count > 0, args.isEmpty else { fail("usage: stream [--count N] [--out DIR]") }
  var saved = 0

  do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for try await frame in Burner.stream(user: user) {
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

if command == "run" { args = [args.joined(separator: " ")] }

if command == "install", args.count != 1 { fail("usage: install APP") }

do {
  let output = try await forward(command, args, user: user)
  if !output.isEmpty { print(output) }
} catch {
  fail("\(error)")
}
