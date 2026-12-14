import Foundation
import StagehandShared

let usage = """
  usage: stagehand [--user USER] <command> [args]
  --user picks the stage account, and can be left out while there is only one
  X,Y and x,y,w,h are global points; an X,Y must lie on a display
    users                          list stage accounts and whether each is logged in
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

// Account commands name their account; they run as this account and work while the stage account is logged out.
if ["users", "create", "setup", "delete", "password"].contains(command) {
  guard command == "users" ? args.isEmpty : args.count == 1 else { fail(command == "users" ? "usage: users" : "usage: \(command) USER") }

  do {
    switch command {
    case "users":
      for user in Stagehand.users() {
        let loggedIn = (try? await Stagehand.send("display", user: user, timeout: 5))?.ok == true
        print("\(user)\(loggedIn ? " logged in" : "")")
      }
    case "create": print(try await Stagehand.create(user: args[0]))
    case "setup": print(try await Stagehand.setup(user: args[0]))
    case "delete": print(try await Stagehand.delete(user: args[0]))
    default: try ScreenSharing.storePassword(user: args[0])
    }
  } catch {
    fail("\(error)")
  }

  exit(0)
}

let user: String

if let named = namedUser {
  user = named
} else {
  let users = Stagehand.users()
  guard users.count == 1 else { fail(users.isEmpty ? "no stage account; make one with `stagehand create USER`" : "pick a stage account with --user: \(users.joined(separator: ", "))") }
  user = users[0]
}

// Session commands talk to Screen Sharing from this account, so they work while the stage account is logged out.
if ["login", "logout"].contains(command) {
  do {
    print(command == "login" ? try await Stagehand.login(user: user) : try await Stagehand.logout(user: user))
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
  let destination = outFile.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-shot-\(Int(Date().timeIntervalSince1970 * 1000)).png")

  do {
    let (png, mapping) = try await Stagehand.shot(user: user, region: try args.first.map(rect), onePixelPerPoint: onePixelPerPoint)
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
    print("dismissed \(try await Stagehand.dismissBanners(user: user)) banners")
  } catch {
    fail("\(error)")
  }

  exit(0)
}

if command == "stream" {
  let count = option("--count").map { Int($0) ?? 0 } ?? 4
  let folder = URL(fileURLWithPath: option("--out") ?? FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-stream-\(Int(Date().timeIntervalSince1970))").path)
  guard count > 0, args.isEmpty else { fail("usage: stream [--count N] [--out DIR]") }
  var saved = 0

  do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for try await frame in Stagehand.stream(user: user) {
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

if command == "install" {
  guard args.count == 1 else { fail("usage: install APP") }
  args = [publish(app: args[0])]
}

let response: Response

do {
  // A device that reconnects makes every session write its input settings again, so the stage copy stays current.
  // An agent too old to take them gets them on the first command after its update.
  if command != "update" { try await Stagehand.syncInputs(user: user) }
  response = try await Stagehand.send(command, args, user: user)
} catch {
  fail("\(error)")
}

// Every local account can read the shared folder, so the app's copy goes once the agent has its own.
if command == "install" { try? FileManager.default.removeItem(atPath: args[0]) }

guard response.ok else { fail(response.output) }
if !response.output.isEmpty { print(response.output, terminator: response.output.hasSuffix("\n") ? "" : "\n") }
