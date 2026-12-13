import CoreGraphics
import Foundation

// Stage accounts keep Do Not Disturb on, which holds back ordinary notifications. System Settings notices (background
// items, added extensions, blocked data access) show through it and stay until dismissed, so they are swiped away.
extension Stagehand {
  // Do Not Disturb's state can't be read, so this toggles it, which turns it on only in an account where it is off.
  static func toggleDoNotDisturb(user: String) async throws {
    let response = try await send("key", ["2", "ctrl", "option", "cmd"], user: user)
    guard response.ok else { throw StagehandError.refused(response.output) }
  }

  // Swipes the top banner off the main display until a swipe changes nothing there, and returns how many went.
  public static func dismissBanners(user: String, limit: Int = 30) async throws -> Int {
    let all = try await displays(user: user)
    guard let main = (all.first(where: \.main) ?? all.first)?.frame else { throw StagehandError.refused("the stage session has no display") }
    let area = CGRect(x: main.maxX - 400, y: main.minY, width: 400, height: 300)
    let from = "\(Int(main.maxX) - 200),\(Int(main.minY) + 90)"
    let to = "\(Int(main.maxX) - 1),\(Int(main.minY) + 90)"
    let password = try ScreenSharing.password(user: user)
    let viewer = try await offThread { try ScreenSharing.attach(user: user, password: password) }
    let layout = try framebufferLayout(viewer, all)
    var before = try await offThread { try captureArea(viewer, area, layout).bytes }

    for swiped in 0..<limit {
      let response = try await send("drag", [from, to], user: user)
      guard response.ok else { throw StagehandError.refused(response.output) }
      try await Task.sleep(for: .seconds(1))
      let after = try await offThread { try captureArea(viewer, area, layout).bytes }
      // A swipe over the bare desktop changes at most a few pixels; one that takes a banner away changes thousands.
      let changed = stride(from: 0, to: after.count, by: 4).count { (pixel: Int) -> Bool in
        let distance = (0..<3).reduce(0) { $0 + abs(Int(after[pixel + $1]) - Int(before[pixel + $1])) }
        return distance > 24
      }
      if changed * 4 * 100 < after.count { return swiped }
      before = after
    }

    throw StagehandError.refused("banners were still coming after \(limit) swipes")
  }
}
