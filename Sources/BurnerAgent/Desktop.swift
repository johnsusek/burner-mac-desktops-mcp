import AppKit

// Empties the Dock down to Finder and Trash and restarts it. The Dock fills itself in with Apple's apps on its first
// launch, which would overwrite anything written before the first login, so this runs in the session afterwards.
func bareDesktop() async throws -> String {
  for (key, value) in [("persistent-apps", "-array"), ("persistent-others", "-array")] {
    let result = try await runProcess("/usr/bin/defaults", ["write", "com.apple.dock", key, value])
    guard result.status == 0 else { throw CommandError("could not write the Dock's \(key): \(result.output)") }
  }

  let recents = try await runProcess("/usr/bin/defaults", ["write", "com.apple.dock", "show-recents", "-bool", "false"])
  guard recents.status == 0 else { throw CommandError("could not write the Dock's show-recents: \(recents.output)") }
  _ = try await runProcess("/usr/bin/killall", ["Dock"])
  return "emptied the Dock, \(try setWallpaper())"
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
