import Foundation

func runProcess(_ executable: String, _ args: [String], timeout: TimeInterval = 600) async throws -> (status: Int32, output: String) {
  try await withCheckedThrowingContinuation { continuation in
    DispatchQueue.global().async {
      continuation.resume(with: Result { try waitForProcess(executable, args, timeout: timeout) })
    }
  }
}

// Output goes to a file, not a pipe: a background child (`run 'server &'`) keeps a pipe open
// and would block the agent until that child exits. Past `timeout` the process's whole group is killed,
// because the agent waits for each command to finish before starting the next one.
private func waitForProcess(_ executable: String, _ args: [String], timeout: TimeInterval) throws -> (status: Int32, output: String) {
  let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("burner-\(UUID().uuidString).log")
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
