import Foundation

// One request per connection: the client writes a JSON Request and shuts down its write side,
// the agent answers with a JSON Response and closes.
//
// `stream` is the exception. After the same Request, the agent writes frames until the client closes:
// each frame is a 4-byte big-endian length and then that many bytes (see `encodeFrame`). The first frame
// is a JSON Response; when it is not ok the agent closes, and when it is ok its output is the frame size
// as "WxH" and every later frame is a JPEG of the main display at one pixel per point.
public let sharedRoot = "/Users/Shared/stagehand"
public let socketPath = sharedRoot + "/agent.sock"

public struct Request: Codable {
  public var command: String
  public var args: [String]

  public init(command: String, args: [String]) {
    self.command = command
    self.args = args
  }
}

public struct Response: Codable {
  public var ok: Bool
  public var output: String
  public var image: Data?

  public init(ok: Bool, output: String, image: Data? = nil) {
    self.ok = ok
    self.output = output
    self.image = image
  }
}

public func encodeFrame(_ payload: Data) -> Data {
  var length = UInt32(payload.count).bigEndian
  return Data(bytes: &length, count: 4) + payload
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

package func readFrame(_ descriptor: Int32) -> Data? {
  guard let header = readExactly(descriptor, 4) else { return nil }
  let length = header.reduce(0) { $0 << 8 | Int($1) }
  return readExactly(descriptor, length)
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
