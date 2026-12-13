import AppKit
import Foundation

// The client attaches the Screen Sharing viewer that wakes the renderer (Stagehand.wakeIfNeeded), because the
// stage password lives in its keychain. The agent tracks whether a wake is needed: from each switch-out until
// a client reports one.
let wakeLock = NSLock()
var wakeNeeded = false
var wakeStatus = "not needed: at the console"

func setWake(needed: Bool, _ status: String) {
  wakeLock.withLock {
    wakeNeeded = needed
    wakeStatus = status
  }
}

// Called before the socket opens, so a client never reads the state from before the agent knew where the session is.
func watchSessionForWake() {
  let center = NSWorkspace.shared.notificationCenter
  center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: nil) { _ in setWake(needed: true, "needed: switched out at \(Date())") }
  center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: nil) { _ in setWake(needed: false, "not needed: at the console since \(Date())") }
  let session = CGSessionCopyCurrentDictionary() as? [String: Any]
  if session?[kCGSessionOnConsoleKey] as? Bool == false { setWake(needed: true, "needed: switched out when the agent started") }
}
