import CommonCrypto
import CryptoKit
import Foundation

// A client of the local Screen Sharing server, speaking Apple's RFB variant with Apple DH auth (security type 30)
// as Screen Sharing.app does. Connecting as a user attaches a viewer to that user's session, or logs the user in
// when they have none: the server creates the session while it holds back its answer to the session request.
public enum ScreenSharing {
  static let keychainService = "stagehand-vnc"

  // Stores the stage account's password in this account's login keychain; /usr/bin/security prompts for it on the terminal.
  public static func storePassword(user: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = ["add-generic-password", "-U", "-s", keychainService, "-a", user, "-w"]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw StagehandError.screenSharing("security could not store the password (exit \(process.terminationStatus))") }
  }

  // Read through /usr/bin/security, which created the item and so is on its access list without a prompt.
  // The item's account is the stage user's short name.
  public static func credentials() throws -> (user: String, password: String) {
    let attributes = try security(["find-generic-password", "-s", keychainService])
    guard let match = attributes.firstMatch(of: #/"acct"<blob>="([^"]+)"/#) else { throw StagehandError.screenSharing("no keychain item \(keychainService) has an account name") }
    let user = String(match.1)
    var password = try security(["find-generic-password", "-s", keychainService, "-a", user, "-w"])
    if password.hasSuffix("\n") { password.removeLast() }
    return (user, password)
  }

  static func security(_ args: [String]) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw StagehandError.screenSharing("no keychain item \(keychainService) in this account; store the stage password with `stagehand password USER`") }
    return String(decoding: output, as: UTF8.self)
  }

  // Each field is 64 bytes: the text, a NUL, then random filler.
  static func credentialBlock(_ user: String, _ password: String) -> [UInt8] {
    [user, password].flatMap { text in
      let raw = Array(text.utf8.prefix(63)) + [0]
      var filler = [UInt8](repeating: 0, count: 64 - raw.count)
      _ = SecRandomCopyBytes(kSecRandomDefault, filler.count, &filler)
      return raw + filler
    }
  }

  static func aesECB(_ input: [UInt8], _ key: [UInt8]) throws -> [UInt8] {
    var output = [UInt8](repeating: 0, count: input.count)
    var moved = 0
    let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), key, key.count, nil, input, input.count, &output, output.count, &moved)
    guard status == kCCSuccess else { throw StagehandError.screenSharing("AES failed (\(status))") }
    return output
  }

  static func hexBytes(_ text: String) -> [UInt8] {
    let digits = Array(text.utf8)
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16)! }
  }

  // Connects as `user`, pulls frames for `hold` seconds and disconnects. Returns the number of frame bytes received.
  // Blocks for the whole connection, up to a minute more while a login is in progress.
  public static func view(user: String, password: String, hold: TimeInterval = 10) throws -> Int {
    let connection = socket(AF_INET, SOCK_STREAM, 0)
    guard connection >= 0 else { throw StagehandError.screenSharing("socket: \(errnoText())") }
    defer { close(connection) }
    var noSignal: Int32 = 1
    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(5900).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(connection, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard connected == 0 else { throw StagehandError.screenSharing("connect to Screen Sharing on 127.0.0.1:5900: \(errnoText()); turn on Screen Sharing in System Settings > General > Sharing") }

    func setTimeout(_ seconds: Double) {
      var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32(seconds.truncatingRemainder(dividingBy: 1) * 1_000_000))
      setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    func receive(_ count: Int) throws -> [UInt8] {
      guard let data = readExactly(connection, count) else { throw StagehandError.screenSharing("Screen Sharing closed the connection or stopped answering") }
      return [UInt8](data)
    }

    func number(_ bytes: [UInt8]) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

    func send(_ bytes: [UInt8]) throws {
      guard writeAll(connection, Data(bytes)) else { throw StagehandError.screenSharing("write to Screen Sharing: \(errnoText())") }
    }

    setTimeout(5)
    _ = try receive(12)
    try send(Array("RFB 003.889\n".utf8))
    let types = try receive(number(try receive(1)))
    guard types.contains(30) else { throw StagehandError.screenSharing("Screen Sharing does not offer Apple DH auth (types \(types))") }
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
    guard number(try receive(4)) == 0 else { throw StagehandError.screenSharing("Screen Sharing refused the password for \(user); store it again with `stagehand password \(user)`") }

    // 0xc1 makes the server describe the console session and wait for the client to pick one;
    // 0x01 would attach straight to the console.
    try send([0xc1])
    _ = try receive(20)
    _ = try receive(number(try receive(4)))
    _ = try receive(number(try receive(2)))

    // Session request: length 200, a fixed header, this host's short name in 64 bytes, then the credentials again.
    // A logged-out user is logged in before the answer comes back.
    var hostName = [CChar](repeating: 0, count: 256)
    gethostname(&hostName, hostName.count)
    let host = Array((String(cString: hostName).split(separator: ".").first ?? "").utf8.prefix(63))
    try send(hexBytes("00c80002000000000200") + host + [UInt8](repeating: 0, count: 64 - host.count) + (try aesECB(credentialBlock(user, password), key)))
    setTimeout(60)
    _ = try receive(number(try receive(2)))

    // Viewer info as Screen Sharing.app sends it, then plain RFB in place of its 0x12 stream encryption setup:
    // raw encoding only, and a 64x64 frame request every half second.
    try send(hexBytes("2100003e0001000000020000000700000001000000000000001b0000000200000001b0000c0390000000000040000000000000000000000000000000000000000000"))
    try send([2, 0, 0, 1, 0, 0, 0, 0])
    setTimeout(0.5)
    let deadline = Date().addingTimeInterval(hold)
    var received = 0
    var buffer = [UInt8](repeating: 0, count: 65536)

    while Date() < deadline {
      try send([3, received > 0 ? 1 : 0, 0, 0, 0, 0, 0, 64, 0, 64])
      let count = read(connection, &buffer, buffer.count)
      if count == 0 { break }
      if count > 0 { received += count }
    }

    guard received > 0 else { throw StagehandError.screenSharing("Screen Sharing sent no frames") }
    return received
  }
}
