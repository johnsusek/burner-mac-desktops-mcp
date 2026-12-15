import AppKit
import BurnerCore
import Foundation

func install(_ args: [String]) async throws -> String {
  try need(args, 1, "install APP")
  // Standardized so a path like Foo.app/Contents/.. can't name the destination ~/Applications/.., which is then deleted.
  let source = URL(fileURLWithPath: args[0]).standardizedFileURL
  guard source.pathExtension == "app", let bundleID = Bundle(url: source)?.bundleIdentifier else { throw CommandError("not an app bundle: \(source.path)") }
  let applications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
  let destination = applications.appendingPathComponent(source.lastPathComponent)
  guard destination.path != source.path else { throw CommandError("\(source.path) is already in ~/Applications") }
  NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }

  for _ in 0..<40 where !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty { try await Task.sleep(for: .milliseconds(250)) }

  NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.forceTerminate() }
  try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
  try? FileManager.default.removeItem(at: destination)
  let copy = try await runProcess("/usr/bin/ditto", [source.path, destination.path])
  guard copy.status == 0 else { throw CommandError("ditto failed: \(copy.output)") }
  return try await launch(destination)
}

// Chromium stops painting windows it believes are hidden, which is every window while this session is switched out.
let electronFlags = ["--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--disable-features=CalculateNativeWinOcclusion"]

func launch(_ app: URL) async throws -> String {
  let configuration = NSWorkspace.OpenConfiguration()
  let electron = FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
  let running = Bundle(url: app)?.bundleIdentifier.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? false
  if electron { configuration.arguments = electronFlags }
  _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
  guard electron else { return app.path }
  return running ? "\(app.path) (Electron, already running: quit it and open again to add the paint flags)" : "\(app.path) (Electron, paint flags added)"
}

func appURL(_ name: String) -> URL? {
  if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
  if let url = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })?.bundleURL { return url }
  let bundle = name.hasSuffix(".app") ? name : name + ".app"
  let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
  return folders.map { URL(fileURLWithPath: $0).appendingPathComponent(bundle) }.first { FileManager.default.fileExists(atPath: $0.path) }
}

// TARGET is a URL, a path, a bundle id or an app name, tried in that order.
func openTarget(_ args: [String]) async throws -> String {
  try need(args, 1, "open TARGET")
  let target = args[0]
  let path = (target as NSString).expandingTildeInPath
  let exists = FileManager.default.fileExists(atPath: path)

  if !exists, let url = URL(string: target), (url.scheme?.count ?? 0) > 1 {
    _ = try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
    return target
  }

  guard var resolved = exists ? URL(fileURLWithPath: path) : appURL(target) else { throw CommandError("no URL, file or app named '\(target)'") }
  // The client removes its copy in the shared folder once this returns, so the account opens a copy of its own.
  if resolved.standardizedFileURL.path.hasPrefix(dropFolder + "/") {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("burner-open/\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let copy = folder.appendingPathComponent(resolved.lastPathComponent)
    let result = try await runProcess("/usr/bin/ditto", [resolved.path, copy.path])
    guard result.status == 0 else { throw CommandError("ditto failed: \(result.output)") }
    resolved = copy
  }

  if resolved.pathExtension == "app" { return try await launch(resolved) }
  _ = try await NSWorkspace.shared.open(resolved, configuration: NSWorkspace.OpenConfiguration())
  return resolved.path
}
