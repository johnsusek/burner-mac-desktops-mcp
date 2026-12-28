import AppKit

// Empties the Dock down to Finder and Trash and restarts it. The Dock fills itself in with Apple's apps on its first
// launch, up to a minute after login, and that fill overwrites an earlier empty list. So this waits for the fill first.
func bareDesktop() async throws -> String {
  var waited = 0

  while try await dockAppCount() == 0, waited < 60 {
    try await Task.sleep(for: .seconds(1))
    waited += 1
  }

  let recents = try await runProcess("/usr/bin/defaults", ["write", "com.apple.dock", "show-recents", "-bool", "false"])
  guard recents.status == 0 else { throw CommandError("could not write the Dock's show-recents: \(recents.output)") }

  // A Dock restarted before its first launch is over fills itself in once more, so this empties it until that holds.
  for _ in 0..<3 {
    for (key, value) in [("persistent-apps", "-array"), ("persistent-others", "-array")] {
      let result = try await runProcess("/usr/bin/defaults", ["write", "com.apple.dock", key, value])
      guard result.status == 0 else { throw CommandError("could not write the Dock's \(key): \(result.output)") }
    }

    try await restartDock()
    if try await dockAppCount() == 0 { return "emptied the Dock, \(try setWallpaper())" }
  }

  throw CommandError("the Dock filled itself in again with \(try await dockAppCount()) apps")
}

// launchd can hold a Dock that ran only briefly back for 10 seconds, and the new one fills itself in within a few seconds
// of launching, so this waits for it to launch and then for any fill.
private func restartDock() async throws {
  let old = dockProcess()
  _ = try await runProcess("/usr/bin/killall", ["Dock"])

  for _ in 0..<60 {
    try await Task.sleep(for: .milliseconds(500))
    guard let new = dockProcess(), new != old else { continue }
    try await Task.sleep(for: .seconds(6))
    return
  }

  throw CommandError("the Dock didn't come back within 30 seconds of its restart")
}

private func dockProcess() -> pid_t? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first { !$0.isTerminated }?.processIdentifier }

func dockAppCount() async throws -> Int {
  let result = try await runProcess("/usr/bin/defaults", ["read", "com.apple.dock", "persistent-apps"])
  return result.output.components(separatedBy: "tile-data").count - 1
}

// A black wallpaper, drawn as a small PNG because setDesktopImageURL takes only an image.
func setWallpaper() throws -> String {
  let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
    NSColor.black.setFill()
    rect.fill()
    return true
  }

  guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { throw CommandError("could not draw the wallpaper") }
  let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Burner")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let file = folder.appendingPathComponent("black.png")
  try png.write(to: file)

  for screen in NSScreen.screens {
    try NSWorkspace.shared.setDesktopImageURL(file, for: screen, options: [.imageScaling: NSImageScaling.scaleAxesIndependently.rawValue])
  }

  return "set the wallpaper on \(NSScreen.screens.count) displays"
}
