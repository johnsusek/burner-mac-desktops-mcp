import Foundation
import os

public enum StagehandError: Error, CustomStringConvertible {
  case noAgent(path: String, reason: String)
  case noAnswer
  case timedOut(seconds: Int)
  case refused(String)
  case screenSharing(String)

  public var description: String {
    switch self {
    case .noAgent(let path, let reason): "no agent at \(path) (\(reason)); log the stage account in with `stagehand login`, or set it up with `stagehand setup USER`"
    case .noAnswer: "the agent closed the connection without an answer (wrong uid? see ~/Library/Logs/stagehand-agent.log in the stage account)"
    case .timedOut(let seconds): "the agent did not answer within \(seconds) seconds"
    case .refused(let message), .screenSharing(let message): message
    }
  }
}

public enum Stagehand {
  // Sends one command and returns the agent's answer; a command that fails comes back with ok false, not as a throw.
  // Waits at most `timeout` seconds for the answer, and stops waiting when the task is cancelled.
  public static func send(_ command: String, _ args: [String] = [], user: String, timeout: TimeInterval = 90) async throws -> Response {
    let path = socketPath(user)
    // Cancelling shuts the socket down to unblock the reader, which alone closes it, so a reused descriptor is never touched.
    let state = OSAllocatedUnfairLock(initialState: (connection: Int32(-1), cancelled: false))

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
          continuation.resume(with: Result {
            let connection = try open(path, Request(command: command, args: args))
            var deadline = timeval(tv_sec: Int(timeout), tv_usec: 0)
            setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &deadline, socklen_t(MemoryLayout<timeval>.size))
            let cancelled = state.withLock { $0.connection = connection; return $0.cancelled }
            defer { state.withLock { $0.connection = -1; close(connection) } }
            if cancelled { throw CancellationError() }

            let started = Date()
            let data = readAll(connection)
            if state.withLock({ $0.cancelled }) { throw CancellationError() }
            guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
              if Date().timeIntervalSince(started) >= timeout { throw StagehandError.timedOut(seconds: Int(timeout)) }
              throw StagehandError.noAnswer
            }

            return response
          })
        }
      }
    } onCancel: {
      state.withLock {
        $0.cancelled = true
        if $0.connection >= 0 { shutdown($0.connection, SHUT_RDWR) }
      }
    }
  }

  static func open(_ path: String, _ request: Request) throws -> Int32 {
    let connection = socket(AF_UNIX, SOCK_STREAM, 0)
    guard connection >= 0 else { throw StagehandError.noAgent(path: path, reason: errnoText()) }
    var noSignal: Int32 = 1
    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

    guard withSocketAddress(path, { address, length in connect(connection, address, length) }) == 0 else {
      let reason = errnoText()
      close(connection)
      throw StagehandError.noAgent(path: path, reason: reason)
    }

    writeAll(connection, try JSONEncoder().encode(request))
    shutdown(connection, SHUT_WR)
    return connection
  }
}
