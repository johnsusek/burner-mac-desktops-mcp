import func BurnerCore.rect
import Foundation
import BurnerShared
import SystemConfiguration

let usage = """
  usage: burner <command> [USER] [args]
  USER picks the burner account, and can be left out while there is only one
  X,Y and x,y,w,h are global points; an X,Y must lie on a display
    users [--status]               list GUI session and agent status for each burner account
    create USER [--admin]          make a burner account, set it up and log it in (sudo asks in this terminal)
    setup USER                     reinstall the agent and input settings in a burner account (sudo asks in this terminal)
    delete USER                    log a burner account out and delete it with its home folder (sudo asks in this terminal)
    display                        burner user, Accessibility grant and displays
    shot [x,y,w,h] [--1x] [--out FILE]
                                   capture the burner screen (or a region in points on one display) at the
                                   display's scale, or 1x with --1x, to FILE or a temp file; prints the path,
                                   and on stderr how its pixels map to points
    stream [--count N] [--out DIR] save N live frames (default 4) as JPEGs in DIR or a temp folder; prints each path
    dismiss                        close the notification banners that Do Not Disturb lets through
    move X,Y | glide X,Y X,Y | drag X,Y X,Y | click X,Y [COUNT] | rightclick X,Y [COUNT]
    scroll X,Y LINES               scroll by LINES (-500 to 500) at a point; negative scrolls content down
    pointer X,Y                    move the pointer and print where the session reads it back
    key KEY [cmd shift option ctrl]
                                   press a character's key or a named one, such as return, escape, left or f5
    type TEXT
    windows [APP]                  list windows (all regular apps, or one) with their x,y,w,h in points
    elements [APP]                 list what the front app (or APP) shows, from Accessibility: [REF], kind, label,
                                   value, state and x,y,w,h in points
    press REF                      press an element of the last list, or select a row or focus a field
    place APP x,y,w,h [INDEX]      move and resize an app's window (default: its first)
    activate APP                   bring an app to the front
    close                          close every app's windows, menu-bar apps' too, leaving the apps running
    open TARGET                    open a URL, file, bundle id or app name (Electron apps get flags that keep them painting)
    run COMMAND...                 run a shell command in the burner GUI session; prints its output
    install APP                    copy an .app into the burner account's ~/Applications and relaunch it
    update                         reinstall and restart the agent in the burner account
    login                          log the burner account in over Screen Sharing and wait for its agent
    logout                         quit every app in the burner account and log it out
    tunnel                         print an ssh command that forwards localhost:5901 to Screen Sharing
    vnc                            print a Screen Sharing URL for the burner account, through `tunnel`
    mcp                            serve these commands as MCP tools over stdio
    version                        print burner's version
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

guard let command = args.first, !["-h", "--help", "help"].contains(command) else { fail(usage, status: 2) }
args.removeFirst()

if ["version", "--version"].contains(command) {
  print(Installation.version)
  exit(0)
}

// Root has its own keychain, and the shared folder would end up belonging to it.
guard geteuid() != 0 else { fail("run burner without sudo; it asks for your password when it needs to") }

if command == "mcp" {
  guard args.isEmpty else { fail("usage: mcp") }

  // Without a burner account there is nowhere to publish to yet, and `create` does it.
  if !Burner.users().isEmpty {
    do {
      try Installation.publish()
    } catch {
      FileHandle.standardError.write(Data("burner: couldn't publish the agent: \(error)\n".utf8))
    }
  }

  do {
    try await serveMCP()
  } catch {
    fail("\(error)")
  }

  exit(0)
}

// Account commands name their account; they run as this account and work while the burner account is logged out.
if ["users", "create", "setup", "delete"].contains(command) {
  let admin = command == "create" && args.last == "--admin"
  if admin { args.removeLast() }
  guard command == "users" ? (args.isEmpty || args == ["--status"]) : args.count == 1 else { fail(command == "users" ? "usage: users [--status]" : command == "create" ? "usage: create USER [--admin]" : "usage: \(command) USER") }

  do {
    if command != "users" {
      try Burner.requireAccountName(args[0])
      try Burner.requireTerminal("\(command) \(args[0])")
      try Installation.installRootScript(for: command, args[0])
      if command != "delete" { try Installation.publish() }
    }

    switch command {
    case "users":
      let report = await usersReport(machineReadable: args == ["--status"])
      if !report.isEmpty { print(report) }
    case "create": print(try await Burner.create(user: args[0], admin: admin))
    case "setup": print(try await Burner.setup(user: args[0]))
    default: print(try await Burner.delete(user: args[0]))
    }
  } catch {
    fail("\(error)")
  }

  exit(0)
}

// These take nothing but an account, so a mistyped name is refused instead of acting on the only account.
let takesOnlyUser = ["login", "logout", "display", "update", "close", "dismiss", "tunnel", "vnc"].contains(command)
let namedUser = args.first.flatMap { takesOnlyUser || Burner.users().contains($0) ? $0 : nil }
if namedUser != nil { args.removeFirst() }
guard !takesOnlyUser || args.isEmpty else { fail("usage: \(command) [USER]") }
let user: String

do {
  user = try burnerUser(namedUser)
} catch {
  fail("\(error)")
}

if command == "run", args.isEmpty { fail("usage: run [USER] COMMAND...") }
if command == "open", args.count != 1 { fail("usage: open [USER] TARGET") }
if command == "install", args.count != 1 { fail("usage: install [USER] APP") }

// Screen Sharing.app refuses to connect to its own Mac, so the URL goes through a local port that ssh forwards.
if ["vnc", "tunnel"].contains(command) {
  if command == "vnc" {
    print("vnc://\(user)@localhost:5901")
    exit(0)
  }

  guard let host = SCDynamicStoreCopyLocalHostName(nil) else { fail("this Mac has no local hostname; set one in System Settings > General > Sharing") }
  print("ssh -N -L 5901:127.0.0.1:5900 \(NSUserName())@\(host).local")
  exit(0)
}

if command != "logout" {
  do {
    try Installation.publish()
    if command != "update" { try await AgentUpdates.shared.refresh(user) }
  } catch {
    fail("\(error)")
  }
}

// Session commands talk to Screen Sharing from this account, so they work while the burner account is logged out.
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
  guard args.count <= 1 else { fail("usage: shot [USER] [x,y,w,h] [--1x] [--out FILE]") }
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
  do {
    print("dismissed \(try await Burner.dismissNotices(user: user)) notices")
  } catch {
    fail("\(error)")
  }

  exit(0)
}

if command == "stream" {
  let count = option("--count").map { Int($0) ?? 0 } ?? 4
  let folder = URL(fileURLWithPath: option("--out") ?? FileManager.default.temporaryDirectory.appendingPathComponent("burner-stream-\(Int(Date().timeIntervalSince1970))").path)
  guard count > 0, args.isEmpty else { fail("usage: stream [USER] [--count N] [--out DIR]") }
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

do {
  let output = try await forward(command, args, user: user)
  if !output.isEmpty { print(output) }
} catch {
  fail("\(error)")
}
