import AppKit
import CommonCrypto
import CryptoKit
import Foundation
import StagehandShared

// A switched-out session renders Metal content (web pages, WebKit views) blank until a Screen Sharing viewer
// has attached to it once. The agent connects to the local Screen Sharing server as the stage user, pulls a
// few frames and disconnects; rendering then stays on until logout. The protocol is Apple's Screen Sharing
// RFB variant with Apple DH auth (security type 30), copied from Screen Sharing.app.

let wakeLock = NSLock()
var wakeStatus = "not run since the agent started"
var waking = false

// Runs on every switch-out, and at startup if the session is already switched out (the agent restarts on update).
// While the session is at the console a viewer would attach to the console session, which needs no wake.
func watchSessionForWake() {
  NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: nil) { _ in startWake() }
  let session = CGSessionCopyCurrentDictionary() as? [String: Any]
  if session?[kCGSessionOnConsoleKey] as? Bool == false { startWake() }
}

func startWake() {
  let busy = wakeLock.withLock {
    if waking { return true }
    waking = true
    wakeStatus = "running since \(Date())"
    return false
  }
  if busy { return }

  Thread.detachNewThread {
    var result = ""

    // Screen Sharing may not accept the stage session the instant it switches out.
    for attempt in 1...3 {
      do {
        result = "ok at \(Date()), \(try wake()) bytes of frames"
        break
      } catch {
        result = "failed at \(Date()): \((error as? CommandError)?.message ?? "\(error)")"
        log("wake attempt \(attempt) \(result)")
        if attempt < 3 { sleep(3) }
      }
    }

    log("wake \(result)")
    wakeLock.withLock {
      wakeStatus = result
      waking = false
    }
  }
}

// Read through /usr/bin/security, which created the item and so is on its access list without a prompt.
func stagePassword(_ user: String) throws -> String {
  let process = Process()
  let pipe = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
  process.arguments = ["find-generic-password", "-a", user, "-s", "stagehand-vnc", "-w"]
  process.standardOutput = pipe
  process.standardError = FileHandle.nullDevice
  try process.run()
  let output = pipe.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw CommandError("no keychain item stagehand-vnc for \(user); run /Users/Shared/stagehand/install.sh in the stage account") }
  var password = String(decoding: output, as: UTF8.self)
  if password.hasSuffix("\n") { password.removeLast() }
  return password
}

// Each field is 64 bytes: the text, a NUL, then random filler.
func credentialBlock(_ user: String, _ password: String) -> [UInt8] {
  [user, password].flatMap { text in
    let raw = Array(text.utf8.prefix(63)) + [0]
    var filler = [UInt8](repeating: 0, count: 64 - raw.count)
    _ = SecRandomCopyBytes(kSecRandomDefault, filler.count, &filler)
    return raw + filler
  }
}

func aesECB(_ input: [UInt8], _ key: [UInt8]) throws -> [UInt8] {
  var output = [UInt8](repeating: 0, count: input.count)
  var moved = 0
  let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), key, key.count, nil, input, input.count, &output, output.count, &moved)
  guard status == kCCSuccess else { throw CommandError("AES failed (\(status))") }
  return output
}

func hexBytes(_ text: String) -> [UInt8] {
  let digits = Array(text.utf8)
  return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16)! }
}

// Returns the number of frame bytes received.
func wake() throws -> Int {
  let user = NSUserName()
  let password = try stagePassword(user)
  let connection = socket(AF_INET, SOCK_STREAM, 0)
  guard connection >= 0 else { throw CommandError("socket: \(errnoText())") }
  defer { close(connection) }
  var address = sockaddr_in()
  address.sin_family = sa_family_t(AF_INET)
  address.sin_port = in_port_t(5900).bigEndian
  address.sin_addr.s_addr = inet_addr("127.0.0.1")
  let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(connection, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
  guard connected == 0 else { throw CommandError("connect to Screen Sharing on 127.0.0.1:5900: \(errnoText()); turn on Screen Sharing in System Settings > General > Sharing") }

  func setTimeout(_ seconds: Double) {
    var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32(seconds.truncatingRemainder(dividingBy: 1) * 1_000_000))
    setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
  }

  func receive(_ count: Int) throws -> [UInt8] {
    guard let data = readExactly(connection, count) else { throw CommandError("Screen Sharing closed the connection or stopped answering") }
    return [UInt8](data)
  }

  func number(_ bytes: [UInt8]) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

  func send(_ bytes: [UInt8]) throws {
    guard writeAll(connection, Data(bytes)) else { throw CommandError("write to Screen Sharing: \(errnoText())") }
  }

  setTimeout(5)
  _ = try receive(12)
  try send(Array("RFB 003.889\n".utf8))
  let types = try receive(number(try receive(1)))
  guard types.contains(30) else { throw CommandError("Screen Sharing does not offer Apple DH auth (types \(types))") }
  try send([30])

  let header = try receive(4)
  let keyLength = number(Array(header[2...]))
  let prime = try receive(keyLength)
  let serverPublic = try receive(keyLength)
  var secret = [UInt8](repeating: 0, count: keyLength)
  _ = SecRandomCopyBytes(kSecRandomDefault, keyLength, &secret)
  let clientPublic = modPow(Array(header[0..<2]), secret, prime)
  let key = Array(Insecure.MD5.hash(data: modPow(serverPublic, secret, prime)))
  try send(try aesECB(credentialBlock(user, password), key) + clientPublic)
  guard number(try receive(4)) == 0 else { throw CommandError("Screen Sharing refused the stage password; store it again with /Users/Shared/stagehand/install.sh") }

  // 0xc1 makes the server describe the console session and wait for the client to pick one;
  // 0x01 would attach straight to the console.
  try send([0xc1])
  _ = try receive(20)
  _ = try receive(number(try receive(4)))
  _ = try receive(number(try receive(2)))

  // Session request: length 200, a fixed header, this host's short name in 64 bytes, then the credentials again.
  var hostName = [CChar](repeating: 0, count: 256)
  gethostname(&hostName, hostName.count)
  let host = Array((String(cString: hostName).split(separator: ".").first ?? "").utf8.prefix(63))
  try send(hexBytes("00c80002000000000200") + host + [UInt8](repeating: 0, count: 64 - host.count) + (try aesECB(credentialBlock(user, password), key)))
  _ = try receive(number(try receive(2)))

  // Viewer info as Screen Sharing.app sends it, then plain RFB in place of its 0x12 stream encryption setup:
  // raw encoding only, and a 64x64 frame request every half second.
  try send(hexBytes("2100003e0001000000020000000700000001000000000000001b0000000200000001b0000c0390000000000040000000000000000000000000000000000000000000"))
  try send([2, 0, 0, 1, 0, 0, 0, 0])
  setTimeout(0.5)
  let deadline = Date().addingTimeInterval(10)
  var received = 0
  var buffer = [UInt8](repeating: 0, count: 65536)

  while Date() < deadline {
    try send([3, received > 0 ? 1 : 0, 0, 0, 0, 0, 0, 64, 0, 64])
    let count = read(connection, &buffer, buffer.count)
    if count == 0 { break }
    if count > 0 { received += count }
  }

  guard received > 0 else { throw CommandError("Screen Sharing sent no frames") }
  return received
}

// Big-endian modular exponentiation for the DH exchange, by Montgomery multiplication on 32-bit limbs.
// The result has the modulus's length. The modulus is odd, as a DH prime is.
func modPow(_ base: [UInt8], _ exponent: [UInt8], _ modulus: [UInt8]) -> [UInt8] {
  func limbs(_ bytes: [UInt8], _ count: Int) -> [UInt32] {
    var result = [UInt32](repeating: 0, count: count)
    for (index, byte) in bytes.reversed().enumerated() { result[index / 4] |= UInt32(byte) << (8 * UInt32(index % 4)) }
    return result
  }

  let size = (modulus.count + 3) / 4
  let modulusLimbs = limbs(modulus, size)
  var inverse: UInt32 = 1
  for _ in 0..<5 { inverse = inverse &* (2 &- modulusLimbs[0] &* inverse) }
  let factor = 0 &- inverse

  // value has size + 1 limbs and is below twice the modulus.
  func reduce(_ value: inout [UInt32]) {
    var below = value[size] == 0

    if below {
      below = false

      for index in stride(from: size - 1, through: 0, by: -1) where value[index] != modulusLimbs[index] {
        below = value[index] < modulusLimbs[index]
        break
      }
    }

    if below { return }

    var borrow: Int64 = 0

    for index in 0...size {
      let difference = Int64(value[index]) - Int64(index < size ? modulusLimbs[index] : 0) + borrow
      value[index] = UInt32(truncatingIfNeeded: difference)
      borrow = difference < 0 ? -1 : 0
    }
  }

  func multiply(_ left: [UInt32], _ right: [UInt32]) -> [UInt32] {
    var total = [UInt32](repeating: 0, count: size + 2)

    for outer in 0..<size {
      var carry: UInt64 = 0

      for inner in 0..<size {
        let sum = UInt64(total[inner]) + UInt64(left[inner]) * UInt64(right[outer]) + carry
        total[inner] = UInt32(truncatingIfNeeded: sum)
        carry = sum >> 32
      }

      var sum = UInt64(total[size]) + carry
      total[size] = UInt32(truncatingIfNeeded: sum)
      total[size + 1] = UInt32(sum >> 32)
      let quotient = total[0] &* factor
      carry = (UInt64(total[0]) + UInt64(quotient) * UInt64(modulusLimbs[0])) >> 32

      for inner in 1..<size {
        sum = UInt64(total[inner]) + UInt64(quotient) * UInt64(modulusLimbs[inner]) + carry
        total[inner - 1] = UInt32(truncatingIfNeeded: sum)
        carry = sum >> 32
      }

      sum = UInt64(total[size]) + carry
      total[size - 1] = UInt32(truncatingIfNeeded: sum)
      total[size] = total[size + 1] + UInt32(sum >> 32)
    }

    var result = Array(total[0...size])
    reduce(&result)
    return Array(result[0..<size])
  }

  // R^2 mod m by doubling 1 2*32*size times, to move values into Montgomery form.
  var square = [UInt32](repeating: 0, count: size + 1)
  square[0] = 1

  for _ in 0..<(64 * size) {
    var carry: UInt32 = 0

    for index in 0...size {
      let next = square[index] >> 31
      square[index] = square[index] << 1 | carry
      carry = next
    }

    reduce(&square)
  }

  let rSquared = Array(square[0..<size])
  var one = [UInt32](repeating: 0, count: size)
  one[0] = 1
  let baseForm = multiply(limbs(base, size), rSquared)
  var result = multiply(one, rSquared)

  for byte in exponent {
    for bit in stride(from: 7, through: 0, by: -1) {
      result = multiply(result, result)
      if byte >> bit & 1 == 1 { result = multiply(result, baseForm) }
    }
  }

  result = multiply(result, one)
  return (0..<modulus.count).map { index in
    let position = modulus.count - 1 - index
    return UInt8(truncatingIfNeeded: result[position / 4] >> (8 * UInt32(position % 4)))
  }
}
