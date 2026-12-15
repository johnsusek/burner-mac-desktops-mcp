import BurnerCore
import CoreGraphics
import Foundation

// Pixels of the framebuffer, which covers every display at its pixel scale from the top-left corner of their union.
// Rows are BGRX, 4 bytes a pixel.
public struct Canvas {
  public let x: Int
  public let y: Int
  public let width: Int
  public let height: Int
  public var bytes: [UInt8]

  public init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    bytes = [UInt8](repeating: 0, count: width * height * 4)
  }

  public var image: CGImage {
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }
}

// A Screen Sharing viewer attached to one user's session, made by `ScreenSharing.attach`. Closing it detaches.
public final class Viewer {
  let connection: Int32
  public internal(set) var width = 0
  public internal(set) var height = 0

  init(connection: Int32) { self.connection = connection }

  deinit { close(connection) }

  func receive(_ count: Int) throws -> [UInt8] {
    guard let data = readExactly(connection, count) else { throw BurnerError.screenSharing("Screen Sharing closed the connection or stopped answering") }
    return [UInt8](data)
  }

  func send(_ bytes: [UInt8]) throws {
    guard writeAll(connection, Data(bytes)) else { throw BurnerError.screenSharing("write to Screen Sharing: \(errnoText())") }
  }

  func setTimeout(_ seconds: Double) {
    var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32(seconds.truncatingRemainder(dividingBy: 1) * 1_000_000))
    setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
  }

  // The whole of a region, waiting up to `timeout` seconds for the server to send it.
  public func capture(x: Int, y: Int, width: Int, height: Int, timeout: Double = 15) throws -> Canvas {
    var canvas = Canvas(x: x, y: y, width: width, height: height)
    try request(canvas, incremental: false)
    setTimeout(timeout)
    var covered = 0
    let size = (self.width, self.height)

    while covered < width * height {
      covered += try applyUpdate(&canvas) ?? 0
      guard (self.width, self.height) == size else { throw BurnerError.screenSharing("the burner session's displays changed during the capture") }
    }

    return canvas
  }

  // An incremental request is answered only once something in the region changes.
  public func request(_ canvas: Canvas, incremental: Bool) throws {
    try send([3, incremental ? 1 : 0] + be16(canvas.x) + be16(canvas.y) + be16(canvas.width) + be16(canvas.height))
  }

  public func readable(within seconds: Double) -> Bool {
    var target = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
    return poll(&target, 1, Int32(seconds * 1000)) > 0
  }

  // Reads one server message. A framebuffer update is drawn into the canvas and returns how many of the canvas's
  // pixels it covered; any other message returns nil, so a caller waiting with `readable` never blocks on a frame
  // that an unchanged screen won't send. Type 20 is Apple's: a pad byte, a 2-byte length and that many bytes.
  public func applyUpdate(_ canvas: inout Canvas) throws -> Int? {
    let type = try receive(1)[0]

    switch type {
    case 0:
      var covered = 0

      for _ in 0..<number(try receive(3).dropFirst()) {
        let header = try receive(12)
        let encoding = number(header[8..<12])

        // DesktopSize (-223): the framebuffer is now the rectangle's size, with no pixels following.
        if encoding == 0xffff_ff21 {
          width = number(header[4..<6])
          height = number(header[6..<8])
          continue
        }

        guard encoding == 0 else { throw BurnerError.screenSharing("Screen Sharing sent encoding \(encoding), not raw") }
        covered += try drawRect(x: number(header[0..<2]), y: number(header[2..<4]), width: number(header[4..<6]), height: number(header[6..<8]), into: &canvas)
      }

      return covered
    case 2: return nil
    case 3: _ = try receive(number(try receive(7).dropFirst(3)))
    case 20: _ = try receive(number(try receive(3).dropFirst()))
    default: throw BurnerError.screenSharing("Screen Sharing sent message type \(type), which burner does not read")
    }

    return nil
  }

  // Reads the rectangle a row at a time, keeping only the part inside the canvas.
  func drawRect(x: Int, y: Int, width: Int, height: Int, into canvas: inout Canvas) throws -> Int {
    let left = max(x, canvas.x)
    let right = min(x + width, canvas.x + canvas.width)
    var row = [UInt8](repeating: 0, count: width * 4)
    var covered = 0

    for line in y..<y + height {
      let complete = row.withUnsafeMutableBytes { raw in
        var offset = 0

        while offset < raw.count {
          let got = read(connection, raw.baseAddress! + offset, raw.count - offset)
          if got <= 0 { return false }
          offset += got
        }

        return true
      }
      guard complete else { throw BurnerError.screenSharing("Screen Sharing closed the connection or stopped answering") }
      guard line >= canvas.y, line < canvas.y + canvas.height, left < right else { continue }

      let start = ((line - canvas.y) * canvas.width + left - canvas.x) * 4
      canvas.bytes.replaceSubrange(start..<start + (right - left) * 4, with: row[(left - x) * 4..<(right - x) * 4])
      covered += right - left
    }

    return covered
  }
}

func number<Bytes: Sequence>(_ bytes: Bytes) -> Int where Bytes.Element == UInt8 { bytes.reduce(0) { $0 << 8 | Int($1) } }

func be16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xff), UInt8(value & 0xff)] }
