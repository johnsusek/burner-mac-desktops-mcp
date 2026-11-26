import CoreGraphics
import Foundation
import StagehandShared

// Runs in the stage account's GUI session (started by its LaunchAgent) and serves one request at a time
// from the single uid given by --allow-uid. Everything it runs belongs to that GUI session and uses this
// app's Accessibility and Screen Recording grants.

func log(_ message: String) { FileHandle.standardError.write(Data("\(Date()) \(message)\n".utf8)) }

func fail(_ message: String) -> Never {
  log("fatal: \(message)")
  exit(1)
}

let arguments = CommandLine.arguments

guard let flagIndex = arguments.firstIndex(of: "--allow-uid"), flagIndex + 1 < arguments.count, let allowedUID = uid_t(arguments[flagIndex + 1]) else { fail("usage: StagehandAgent --allow-uid UID") }

// A client that hangs up before its answer would otherwise kill the agent on the write.
signal(SIGPIPE, SIG_IGN)
CGRequestPostEventAccess()
CGRequestScreenCaptureAccess()

let listener = socket(AF_UNIX, SOCK_STREAM, 0)
guard listener >= 0 else { fail("socket: \(errnoText())") }
unlink(socketPath)
guard withSocketAddress({ address, length in bind(listener, address, length) }) == 0 else { fail("bind \(socketPath): \(errnoText())") }
chmod(socketPath, 0o666)
guard listen(listener, 8) == 0 else { fail("listen: \(errnoText())") }
log("listening on \(socketPath) for uid \(allowedUID)")

func serve(_ connection: Int32) {
  defer { close(connection) }
  var peerUID: uid_t = 0
  var peerGID: gid_t = 0

  guard getpeereid(connection, &peerUID, &peerGID) == 0, peerUID == allowedUID else {
    log("refused a connection from uid \(peerUID)")
    return
  }

  let response: Response

  if let request = try? JSONDecoder().decode(Request.self, from: readAll(connection)) {
    response = handle(request)
  } else {
    response = Response(ok: false, output: "unreadable request")
  }

  writeAll(connection, (try? JSONEncoder().encode(response)) ?? Data())
}

Thread.detachNewThread {
  while true {
    let connection = accept(listener, nil, nil)
    if connection >= 0 { serve(connection) }
  }
}

// The main run loop keeps NSWorkspace's list of running apps current.
RunLoop.main.run()
