import AppKit
import BurnerCore
import Foundation
import Security

// The published copy must meet this agent's designated requirement (same bundle id and signer):
// anything else would lose the Accessibility grant, or be someone else's code
// planted in the world-writable shared folder.
func checkSignature(_ candidate: URL) throws {
  var running: SecCode?
  var runningStatic: SecStaticCode?
  var requirement: SecRequirement?
  var staged: SecStaticCode?

  guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
    SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
    SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement) == errSecSuccess,
    SecStaticCodeCreateWithPath(candidate as CFURL, [], &staged) == errSecSuccess, let staged
  else { throw CommandError("could not read the code signatures") }

  let status = SecStaticCodeCheckValidity(staged, SecCSFlags(rawValue: kSecCSStrictValidate), requirement)
  guard status == errSecSuccess else { throw CommandError("\(candidate.path) is not signed like the running agent (OSStatus \(status))") }
}

// Replaces this app with the published copy, then exits so launchd's KeepAlive starts the new one.
func update() async throws -> String {
  let installed = Bundle.main.bundleURL
  let staged = installed.deletingLastPathComponent().appendingPathComponent(".BurnerAgent-new.app")
  try? FileManager.default.removeItem(at: staged)
  let copy = try await runProcess("/usr/bin/ditto", [sharedRoot + "/BurnerAgent.app", staged.path])
  guard copy.status == 0 else { throw CommandError("ditto failed: \(copy.output)") }
  try checkSignature(staged)
  _ = try FileManager.default.replaceItemAt(installed, withItemAt: staged)
  DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { exit(0) }
  return "updated \(installed.path); restarting"
}

// Quits every app the way the Quit menu does and force-quits whatever is left after 10 seconds (an app showing a
// save dialog, for one). Finder is left to the logout, because force-quitting it only relaunches it.
// Then it sends "really log out" to this session's own loginwindow, picked by pid, which works on a locked screen too.
// Ruled out: `launchctl reboot logout` logged out the console user instead; loginwindow runs with real uid 0, so this
// account can't signal it; the Log Out shortcut goes nowhere while the screen is locked.
func logout() async throws -> String {
  let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.finder" }
  apps.forEach { $0.terminate() }
  func running() -> [NSRunningApplication] { apps.filter { kill($0.processIdentifier, 0) == 0 } }

  for _ in 0..<40 where !running().isEmpty { try await Task.sleep(for: .milliseconds(250)) }

  let stuck = running()
  stuck.forEach { $0.forceTerminate() }
  // runningApplications lists only this session's apps, so this is never another session's loginwindow.
  guard let loginwindow = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first else { throw CommandError("this session has no loginwindow to log it out") }
  let loginPID = loginwindow.processIdentifier

  DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
    let target = NSAppleEventDescriptor(processIdentifier: loginPID)
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReallyLogOut), targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))

    do {
      _ = try event.sendEvent(options: [.noReply], timeout: 10)
    } catch {
      log("logout event failed: \(error)")
    }
  }

  let names = stuck.map { $0.localizedName ?? "pid \($0.processIdentifier)" }
  return "quit \(apps.count) apps\(names.isEmpty ? "" : ", force-quit \(names.joined(separator: ", "))"); logging out \(NSUserName())"
}
