import AppKit
import CoreGraphics
import Foundation
import BurnerCore

// Runs in the burner account's GUI session (started by its LaunchAgent) and serves the single uid given by
// --allow-uid. Connections are read independently. One executor runs commands in the GUI session with this app's
// Accessibility grant.

func log(_ message: String) { FileHandle.standardError.write(Data("\(Date()) \(message)\n".utf8)) }

func fail(_ message: String) -> Never {
  log("fatal: \(message)")
  exit(1)
}

let arguments = CommandLine.arguments

// `burner create` launches the published agent through LaunchServices with this flag, so the check reads the agent's
// own Accessibility grant rather than the caller's.
if arguments.count == 2, arguments[1] == "--check-access" {
  print(CGPreflightPostEventAccess())
  exit(0)
}

// account.sh runs the published agent as the burner account with the owner's input settings on stdin, to write them
// into its preference files before it logs in.
if arguments.count == 3, arguments[1] == "--write-inputs" {
  do {
    try InputSettings.write(FileHandle.standardInput.readDataToEndOfFile(), home: arguments[2])
  } catch {
    fail("\(error)")
  }

  exit(0)
}

guard let flagIndex = arguments.firstIndex(of: "--allow-uid"), flagIndex + 1 < arguments.count, let allowedUID = uid_t(arguments[flagIndex + 1]) else { fail("usage: BurnerAgent --allow-uid UID") }

// A client that hangs up before its answer would otherwise kill the agent on the write.
signal(SIGPIPE, SIG_IGN)
CGRequestPostEventAccess()

let listenPath = socketPath(NSUserName())
guard FileManager.default.fileExists(atPath: (listenPath as NSString).deletingLastPathComponent) else { fail("no folder for \(listenPath); run `burner setup \(NSUserName())` in the controlling account") }
let listener = socket(AF_UNIX, SOCK_STREAM, 0)
guard listener >= 0 else { fail("socket: \(errnoText())") }
unlink(listenPath)
guard withSocketAddress(listenPath, { address, length in bind(listener, address, length) }) == 0 else { fail("bind \(listenPath): \(errnoText())") }
chmod(listenPath, 0o666)
guard listen(listener, 8) == 0 else { fail("listen: \(errnoText())") }
log("listening on \(listenPath) for uid \(allowedUID)")

let executor = CommandExecutor()

@Sendable func respond(_ response: Response, on connection: Int32) {
  defer { close(connection) }
  writeAll(connection, (try? JSONEncoder().encode(response)) ?? Data())
}

func serve(_ connection: Int32) {
  var peerUID: uid_t = 0
  var peerGID: gid_t = 0

  guard getpeereid(connection, &peerUID, &peerGID) == 0, peerUID == allowedUID else {
    close(connection)
    log("refused a connection from uid \(peerUID)")
    return
  }

  guard let request = try? JSONDecoder().decode(Request.self, from: readRequest(connection)) else {
    respond(Response(ok: false, output: "unreadable request"), on: connection)
    return
  }

  Task.detached {
    let response = await executor.execute(request)
    DispatchQueue.global().async { respond(response, on: connection) }
  }
}

Thread.detachNewThread {
  while true {
    let connection = accept(listener, nil, nil)
    if connection >= 0 { Thread.detachNewThread { serve(connection) } }
  }
}

// NSWorkspace's list of running apps only follows launches and quits in a process running as an NSApplication;
// a bare run loop keeps the list from startup forever.
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
