import CoreGraphics
import Foundation

// Burner accounts keep Do Not Disturb on, which holds back ordinary notifications. System Settings notices (background
// items, added extensions, blocked data access) show through it and stay until dismissed, so they are swiped away.
extension Burner {
  // Do Not Disturb's state can't be read, so this toggles it, which turns it on only in an account where it is off.
  static func toggleDoNotDisturb(user: String) async throws {
    let response = try await send("key", ["2", "ctrl", "option", "cmd"], user: user)
    guard response.ok else { throw BurnerError.refused(response.output) }
  }

  // Swipes the top banner off the main display until a swipe changes nothing there. With a `duration`, it then
  // keeps watching that corner for that many seconds, or until `quiet` seconds pass with no banner, and swipes
  // only when the corner changes. Returns how many banners went.
  public static func dismissBanners(user: String, duration: TimeInterval = 0, quiet: TimeInterval = .infinity) async throws -> Int {
    let all = try await displays(user: user)
    guard let main = (all.first(where: \.main) ?? all.first)?.frame else { throw BurnerError.refused("the burner session has no display") }
    // Below the menu bar, whose clock would count as a change.
    let area = CGRect(x: main.maxX - 400, y: main.minY + 40, width: 400, height: 260)
    let from = "\(Int(main.maxX) - 200),\(Int(main.minY) + 90)"
    let to = "\(Int(main.maxX) - 1),\(Int(main.minY) + 90)"
    let password = try ScreenSharing.password(user: user)
    let viewer = try await offThread { try ScreenSharing.attach(user: user, password: password) }
    let layout = try framebufferLayout(viewer, all)
    let capture = { try await offThread { try captureArea(viewer, area, layout).bytes } }

    // A swipe over the bare desktop changes at most a few pixels; one that takes a banner away changes thousands.
    // Every fourth pixel is enough to tell, and this runs every second.
    func differs(_ one: [UInt8], _ other: [UInt8]) -> Bool {
      var changed = 0
      var sampled = 0

      for pixel in stride(from: 0, to: one.count, by: 16) {
        let distance = abs(Int(one[pixel]) - Int(other[pixel])) + abs(Int(one[pixel + 1]) - Int(other[pixel + 1])) + abs(Int(one[pixel + 2]) - Int(other[pixel + 2]))
        if distance > 24 { changed += 1 }
        sampled += 1
      }

      return changed * 100 >= sampled
    }

    // Returns the corner once a swipe leaves it unchanged, and how many swipes took something away before that.
    func swipe(_ start: [UInt8]) async throws -> (clear: [UInt8], count: Int) {
      var before = start

      for swiped in 0..<30 {
        let response = try await send("drag", [from, to], user: user)
        guard response.ok else { throw BurnerError.refused(response.output) }
        try await Task.sleep(for: .seconds(1))
        let after = try await capture()
        if !differs(after, before) { return (after, swiped) }
        before = after
      }

      throw BurnerError.refused("banners were still coming after 30 swipes")
    }

    var (clear, dismissed) = try await swipe(try await capture())
    let start = Date()
    var lastBanner = start

    while Date().timeIntervalSince(start) < duration && Date().timeIntervalSince(lastBanner) < quiet {
      try await Task.sleep(for: .seconds(1))
      let now = try await capture()
      guard differs(now, clear) else { continue }
      let result = try await swipe(now)
      clear = result.clear
      dismissed += result.count
      if result.count > 0 { lastBanner = Date() }
    }

    return dismissed
  }
}
