import BurnerCore
import CommonCrypto
import CryptoKit
import Foundation

// A client of the local Screen Sharing server, speaking Apple's RFB variant with Apple DH auth (security type 30)
// as Screen Sharing.app does. Connecting as a user attaches a viewer to that user's session, or logs the user in
// when they have none: the server creates the session while it holds back its answer to the session request.
public enum ScreenSharing {
  static let keychainService = "burner-vnc"

  // Burner passwords live in this account's login keychain, one item per burner account, created and read only through
  // /usr/bin/security, which is then on the item's access list and reads it without a prompt.
  // The password goes in on its stdin, never in arguments.
  public static func storePassword(user: String, password: String) throws {
    let process = Process()
    let input = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = ["-i"]
    process.standardInput = input
    try process.run()
    input.fileHandleForWriting.write(Data("add-generic-password -U -s \(keychainService) -a \(user) -w \(password)\n".utf8))
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw BurnerError.screenSharing("security could not store the password (exit \(process.terminationStatus))") }
  }

  public static func password(user: String) throws -> String {
    var password = try security(["find-generic-password", "-s", keychainService, "-a", user, "-w"], or: "no keychain item \(keychainService) for \(user) in this account; delete the account with `burner delete \(user)` and create it again")
    if password.hasSuffix("\n") { password.removeLast() }
    return password
  }

  public static func forgetPassword(user: String) throws {
    _ = try security(["delete-generic-password", "-s", keychainService, "-a", user], or: "no keychain item \(keychainService) for \(user) to delete")
  }

  static func security(_ args: [String], or failure: String) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw BurnerError.screenSharing(failure) }
    return String(decoding: output, as: UTF8.self)
  }

  // Apple DH auth doesn't authenticate the server, so the password goes to 5900 only while launchd holds that port for
  // Screen Sharing. With Screen Sharing off, any account could listen there.
  static func requireScreenSharing() throws {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["print", "system/com.apple.screensharing"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let listing = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0, listing.contains("service name = vnc-server") else { throw BurnerError.screenSharing("Screen Sharing is off; turn it on in System Settings > General > Sharing") }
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
    guard status == kCCSuccess else { throw BurnerError.screenSharing("AES failed (\(status))") }
    return output
  }

  static func hexBytes(_ text: String) -> [UInt8] {
    let digits = Array(text.utf8)
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16)! }
  }

  // Connects as `user` and attaches a viewer to their session, or logs them in when they have none, which can hold
  // the answer back for up to a minute. Frames come raw as 32-bit BGRX.
  // When the login races the server's own agent, the server never starts capturing for that connection, however often it
  // is asked. A new connection to the session gets its frames, so this connects again.
  public static func attach(user: String, password: String) throws -> Viewer {
    try requireScreenSharing()

    for _ in 0..<3 {
      if let viewer = try connectViewer(user: user, password: password) { return viewer }
    }

    throw BurnerError.screenSharing("Screen Sharing never sent a frame of \(user)'s session")
  }

  // One connection, or nil when no pixels come within 10 seconds of joining the session.
  private static func connectViewer(user: String, password: String) throws -> Viewer? {
    let connection = socket(AF_INET, SOCK_STREAM, 0)
    guard connection >= 0 else { throw BurnerError.screenSharing("socket: \(errnoText())") }
    // The viewer owns the socket from here, so a failed handshake closes it.
    let viewer = Viewer(connection: connection)
    var noSignal: Int32 = 1
    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(5900).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(connection, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard connected == 0 else { throw BurnerError.screenSharing("connect to Screen Sharing on 127.0.0.1:5900: \(errnoText()); turn on Screen Sharing in System Settings > General > Sharing") }

    viewer.setTimeout(5)
    _ = try viewer.receive(12)
    try viewer.send(Array("RFB 003.889\n".utf8))
    let types = try viewer.receive(number(try viewer.receive(1)))
    guard types.contains(30) else { throw BurnerError.screenSharing("Screen Sharing does not offer Apple DH auth (types \(types))") }
    try viewer.send([30])

    let header = try viewer.receive(4)
    let keyLength = number(header[2...])
    let prime = try viewer.receive(keyLength)
    let serverPublic = try viewer.receive(keyLength)
    var secret = [UInt8](repeating: 0, count: keyLength)
    _ = SecRandomCopyBytes(kSecRandomDefault, keyLength, &secret)
    let clientPublic = modPow(Array(header[0..<2]), secret, prime)
    let key = Array(Insecure.MD5.hash(data: modPow(serverPublic, secret, prime)))
    try viewer.send(try aesECB(credentialBlock(user, password), key) + clientPublic)
    guard number(try viewer.receive(4)) == 0 else { throw BurnerError.screenSharing("Screen Sharing refused the password for \(user); delete the account with `burner delete \(user)` and create it again") }

    // 0xc1 makes the server describe the console session and wait for the client to pick one;
    // 0x01 would attach straight to the console.
    try viewer.send([0xc1])
    let size = try viewer.receive(20)
    _ = try viewer.receive(number(try viewer.receive(4)))
    _ = try viewer.receive(number(try viewer.receive(2)))

    // Session request: length 200, a fixed header, this host's short name in 64 bytes, then the credentials again.
    // A logged-out user is logged in before the answer comes back.
    var hostName = [CChar](repeating: 0, count: 256)
    gethostname(&hostName, hostName.count)
    let host = Array((String(cString: hostName).split(separator: ".").first ?? "").utf8.prefix(63))
    try viewer.send(hexBytes("00c80002000000000200") + host + [UInt8](repeating: 0, count: 64 - host.count) + (try aesECB(credentialBlock(user, password), key)))
    viewer.setTimeout(60)
    _ = try viewer.receive(number(try viewer.receive(2)))

    // Viewer info as Screen Sharing.app sends it, then plain RFB in place of its 0x12 stream encryption setup:
    // 32-bit little-endian pixels with red, green and blue at shifts 16, 8 and 0, in raw encoding, plus DesktopSize.
    try viewer.send(hexBytes("2100003e0001000000020000000700000001000000000000001b0000000200000001b0000c0390000000000040000000000000000000000000000000000000000000"))
    try viewer.send([0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
    try viewer.send([2, 0, 0, 2, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0x21])
    viewer.width = number(size[0..<2])
    viewer.height = number(size[2..<4])

    // The size above is the console's. When the chosen session's displays differ, the first update is a DesktopSize
    // rectangle alone, and the server then answers only a request for the whole new framebuffer. It can drop that
    // request while it is still resizing, so the request repeats until pixels come.
    var probe = Canvas(x: 0, y: 0, width: 1, height: 1)
    try viewer.request(probe, incremental: false)
    let deadline = Date().addingTimeInterval(10)
    var asked = Date.distantFuture

    while Date() < deadline {
      if viewer.readable(within: 0.1), let covered = try viewer.applyUpdate(&probe) {
        if covered > 0 { return viewer }
        asked = .distantPast
      }

      if Date().timeIntervalSince(asked) > 0.25 {
        try viewer.send([3, 0, 0, 0, 0, 0] + be16(viewer.width) + be16(viewer.height))
        asked = Date()
      }
    }

    return nil
  }
}
