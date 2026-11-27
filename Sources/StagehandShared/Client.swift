import Foundation
import os

public enum StagehandError: Error, CustomStringConvertible {
  case noAgent(path: String, reason: String)
  case noAnswer
  case refused(String)

  public var description: String {
    switch self {
    case .noAgent(let path, let reason): "no agent at \(path) (\(reason)); log into the stage account and run \(sharedRoot)/install.sh there"
    case .noAnswer: "the agent closed the connection without an answer (wrong uid? see ~/Library/Logs/stagehand-agent.log in the stage account)"
    case .refused(let message): message
    }
  }
}

public enum Stagehand {
  // Sends one command and returns the agent's answer; a command that fails comes back with ok false, not as a throw.
  public static func send(_ command: String, _ args: [String] = [], socket path: String = socketPath) async throws -> Response {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(with: Result {
          let connection = try open(path, Request(command: command, args: args))
          defer { close(connection) }
          guard let response = try? JSONDecoder().decode(Response.self, from: readAll(connection)) else { throw StagehandError.noAnswer }
          return response
        })
      }
    }
  }

  // JPEG frames of the main display at one pixel per point, about `fps` a second, until the caller stops iterating.
  public static func stream(fps: Int = 4, socket path: String = socketPath) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { continuation in
      let connection: Int32

      do {
        connection = try open(path, Request(command: "stream", args: [String(fps)]))
      } catch {
        continuation.finish(throwing: error)
        return
      }

      // Shutting the socket down unblocks the reader, which alone closes it, so a reused descriptor is never touched.
      let isOpen = OSAllocatedUnfairLock(initialState: true)
      continuation.onTermination = { _ in isOpen.withLock { if $0 { shutdown(connection, SHUT_RDWR) } } }

      Thread.detachNewThread {
        defer { isOpen.withLock { $0 = false; close(connection) } }
        guard let first = readFrame(connection), let response = try? JSONDecoder().decode(Response.self, from: first) else { return continuation.finish(throwing: StagehandError.noAnswer) }
        guard response.ok else { return continuation.finish(throwing: StagehandError.refused(response.output)) }

        while let frame = readFrame(connection) {
          if case .terminated = continuation.yield(frame) { break }
        }

        continuation.finish()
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
