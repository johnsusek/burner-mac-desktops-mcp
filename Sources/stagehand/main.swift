import Foundation
import StagehandShared

let usage = """
  usage: stagehand <command> [args]
    display                        stage session, permissions and displays
    shot [x,y,w,h] [--out FILE]    capture the stage screen (or a region in points) to FILE or a temp file; prints the path
    move X,Y | glide X,Y X,Y | drag X,Y X,Y | click X,Y | rightclick X,Y
    key CODE [cmd shift option ctrl]
    type TEXT
    windows [APP]                  list windows (all regular apps, or one) with their x,y,w,h in points
    place APP x,y,w,h [INDEX]      move and resize an app's window (default: its first)
    activate APP                   bring an app to the front
    run COMMAND...                 run a shell command in the stage GUI session; prints its output
    install APP                    copy an .app into the stage account's ~/Applications and relaunch it
    update                         replace the running agent with the one published by build.sh
  """

func fail(_ message: String, status: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("stagehand: \(message)\n".utf8))
  exit(status)
}

func send(_ request: Request) -> Response {
  let connection = socket(AF_UNIX, SOCK_STREAM, 0)
  guard connection >= 0 else { fail("socket: \(errnoText())") }
  defer { close(connection) }
  let connected = withSocketAddress { address, length in connect(connection, address, length) }
  guard connected == 0 else { fail("no agent at \(socketPath) (\(errnoText())); log into the stage account and run \(sharedRoot)/install.sh there") }
  writeAll(connection, (try? JSONEncoder().encode(request)) ?? Data())
  shutdown(connection, SHUT_WR)
  let data = readAll(connection)
  guard let response = try? JSONDecoder().decode(Response.self, from: data) else { fail("the agent closed the connection without an answer (wrong uid? see ~/Library/Logs/stagehand-agent.log in the stage account)") }
  return response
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
var outFile: String?

if command == "shot", let flag = args.firstIndex(of: "--out") {
  guard flag + 1 < args.count else { fail("--out needs a file") }
  outFile = args[flag + 1]
  args.removeSubrange(flag...flag + 1)
}

if command == "run" { args = [args.joined(separator: " ")] }

if command == "install" {
  guard args.count == 1 else { fail("usage: install APP") }
  args = [publish(app: args[0])]
}

let response = send(Request(command: command, args: args))
guard response.ok else { fail(response.output) }

if let image = response.image {
  let destination = outFile.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("stagehand-shot-\(Int(Date().timeIntervalSince1970 * 1000)).png")

  do {
    try image.write(to: destination)
  } catch {
    fail("could not write \(destination.path): \(error.localizedDescription)")
  }

  print(destination.path)
} else if !response.output.isEmpty {
  print(response.output, terminator: response.output.hasSuffix("\n") ? "" : "\n")
}
