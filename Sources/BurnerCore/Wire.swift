import CoreGraphics
import Foundation

// One request per connection: the client writes a JSON Request and a newline and shuts down its write side,
// the agent answers with a JSON Response and closes.
public let sharedRoot = "/Users/Shared/burner"

// The owner's folder inside the root-owned shared folder: the published agent and apps on their way into an account.
public let ownerFiles = "\(sharedRoot)/owner-files"
// Files on their way into a burner account, for `install` and `open`.
public let dropFolder = "\(ownerFiles)/drop"

// Each burner account's folder is made by `account.sh setup` and only that account can write it,
// so no other account can put a socket where its agent's should be.
public func socketPath(_ user: String) -> String { "\(sharedRoot)/\(user)/agent.sock" }

public struct Request: Codable, Sendable {
  public var command: String
  public var args: [String]

  public init(command: String, args: [String]) {
    self.command = command
    self.args = args
  }
}

public struct Response: Codable, Sendable {
  public var ok: Bool
  public var output: String

  public init(ok: Bool, output: String) {
    self.ok = ok
    self.output = output
  }
}

// The agent's `displays` answer, as JSON: each display's frame in global points.
public struct Display: Codable, Sendable {
  public var id: UInt32
  public var frame: CGRect
  public var main: Bool

  public init(id: UInt32, frame: CGRect, main: Bool) {
    self.id = id
    self.frame = frame
    self.main = main
  }
}

package func errnoText() -> String { String(cString: strerror(errno)) }

package func readAll(_ descriptor: Int32) -> Data {
  var data = Data()
  var buffer = [UInt8](repeating: 0, count: 65536)

  while true {
    let count = read(descriptor, &buffer, buffer.count)
    if count <= 0 { return data }
    data.append(buffer, count: count)
  }
}

// Reads one request: JSON up to a newline, which JSONEncoder never writes itself. macOS sometimes loses the end of file of a
// client that shuts its side down while the connection is being accepted, so waiting for that alone can hang.
package func readRequest(_ descriptor: Int32) -> Data {
  var data = Data()
  var buffer = [UInt8](repeating: 0, count: 65536)

  while data.last != UInt8(ascii: "\n") {
    let count = read(descriptor, &buffer, buffer.count)
    if count <= 0 { break }
    data.append(buffer, count: count)
  }

  return data
}

package func readExactly(_ descriptor: Int32, _ count: Int) -> Data? {
  var data = Data(count: count)
  var offset = 0
  let complete = data.withUnsafeMutableBytes { raw in
    while offset < count {
      let got = read(descriptor, raw.baseAddress! + offset, count - offset)
      if got <= 0 { return false }
      offset += got
    }

    return true
  }
  return complete ? data : nil
}

@discardableResult
package func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
  data.withUnsafeBytes { raw in
    var offset = 0

    while offset < raw.count {
      let written = write(descriptor, raw.baseAddress! + offset, raw.count - offset)
      if written <= 0 { return false }
      offset += written
    }

    return true
  }
}

package func withSocketAddress<Result>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) -> Result {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) { raw in
    for (index, byte) in path.utf8.prefix(raw.count - 1).enumerated() { raw[index] = byte }
  }
  return withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
      body(generic, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
}
