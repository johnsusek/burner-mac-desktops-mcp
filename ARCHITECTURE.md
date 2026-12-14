# Architecture

## Components

```
your account                                stage account (background GUI session)
------------                                --------------------------------------
stagehand --- JSON over a Unix socket ----> StagehandAgent (LaunchAgent, Accessibility)
    |         /Users/Shared/stagehand/        posts CGEvents at the session tap
    |         <user>/agent.sock               NSWorkspace, AX windows, zsh
    |
    +-------- Apple RFB on 127.0.0.1:5900 -> Screen Sharing server
              (login, shot, stream, dismiss)  creates or attaches to the session
```

| Component | Runs as | Role |
| --- | --- | --- |
| `stagehand` (`Sources/stagehand`) | Your account | CLI and, as `stagehand mcp`, a stdio MCP server. Handles account, session and capture commands itself and forwards the rest to the agent |
| `StagehandAgent` (`Sources/StagehandAgent`) | Each stage account, in its GUI session | Background app (`LSUIElement`). Serves one uid on a Unix socket and runs input, app, window and shell commands |
| `StagehandShared` (`Sources/StagehandShared`) | Linked into both programs and other Swift apps | Wire types, client, account management, Screen Sharing client, captures, input settings |
| `account.sh` | Root, through sudo | Root half of `create`, `setup` and `delete` |
| `build.sh` | Your account | Builds, signs, installs and publishes, then updates running agents |

The Swift package exposes one product, the `StagehandShared` library. The `stagehand` and `StagehandAgent` executables are package targets.

## Build

`build.sh` does the following, in order:

1. `swift build -c release`
2. Wraps the `StagehandAgent` binary and `Agent/Info.plist` into `.build/StagehandAgent.app`
3. Signs the app and the `stagehand` binary (`codesign --options runtime`) with `$STAGEHAND_IDENTITY`, or the first Developer ID Application identity that `security find-identity` lists
4. Copies the client to `~/.local/bin/stagehand`
5. Publishes `StagehandAgent.app` and `account.sh` to `/Users/Shared/stagehand` (and makes `/Users/Shared/stagehand/drop`)
6. For every logged-in stage account: runs `stagehand --user USER update`, waits 2 seconds, and checks that the new agent answers `display`
7. For logged-out stage accounts, prints a reminder to run `stagehand --user USER update` after their next login

## Account setup

`stagehand create USER`:

- Generates a random 24-character password and stores it in your login keychain (service `stagehand-vnc`, account `USER`)
- Runs `sudo account.sh create` in the current terminal, where you type your password. Without a controlling terminal the command refuses before doing anything
- Creates an admin account with `sysadminctl`, sets its password, creates its home folder, and adds it to the `com.apple.access_screensharing` group
- Pre-writes `com.apple.SetupAssistant` keys and `~/.skipbuddy` so the first login skips Setup Assistant
- Runs setup (below), logs the account in over Screen Sharing, and presses ctrl-option-cmd-D once to turn Do Not Disturb on
- Removes the keychain item again if `account.sh` fails

`account.sh setup`:

| Step | Detail |
| --- | --- |
| Socket folder | Makes `/Users/Shared/stagehand/USER`, owned by the stage account, mode 755 |
| Agent | Copies `StagehandAgent.app` into `~USER/Applications` |
| LaunchAgent | `~USER/Library/LaunchAgents/net.johnsolo.stagehand.agent.plist`: Aqua sessions only, `RunAtLoad`, `KeepAlive`, `--allow-uid <your uid>`, stderr to `~/Library/Logs/stagehand-agent.log` |
| Screen saver | `idleTime 0` in the per-host `com.apple.screensaver` prefs |
| Do Not Disturb shortcut | Binds symbolic hotkey 175 to ctrl-option-cmd-D |
| Input settings | Copies your keyboard, mouse and trackpad preferences into the account's preference files |

`stagehand delete USER` logs the account out first if its agent answers. `account.sh delete` then waits up to 15 seconds for the session to end, removes the account from the Screen Sharing group, runs `sysadminctl -deleteUser`, and removes its shared folder. The client deletes the keychain item last.

## MCP server

`stagehand mcp` (`Sources/stagehand/MCP`) uses the official Swift SDK (`modelcontextprotocol/swift-sdk`) over stdio. Tool calls go through the same code as the CLI (`Sources/stagehand/Commands/Forward.swift`): input settings sync before each agent command, `install` stages the app in the shared folder, and a refusal from the agent (`ok: false`) is returned as a tool error.

| Tools | Arguments |
| --- | --- |
| `users` | none |
| `create`, `setup`, `delete`, `password` | `user` (required). Returns `stagehand <tool> <user>` for a terminal |
| `login`, `logout`, `update`, `display`, `dismiss` | none |
| `shot` | `x`, `y`, `width`, `height` (all or none), `native` |
| `stream` | `count` 1 to 20, default 4 |
| `move`, `pointer` | `x`, `y` |
| `glide`, `drag` | `fromX`, `fromY`, `toX`, `toY` |
| `click`, `rightclick` | `x`, `y`, `count` 1 to 3 |
| `scroll` | `x`, `y`, `lines` -500 to 500 |
| `key` | `code`, `modifiers` (`cmd`, `shift`, `option`, `ctrl`) |
| `type` | `text` |
| `open` | `target` |
| `activate` | `app` |
| `windows` | `app` (optional) |
| `place` | `app`, `x`, `y`, `width`, `height`, `index` |
| `install` | `path` |
| `run` | `command` |

Every tool except `users` and the four account tools also takes `user`. Captures scale to `min(1, 1920 / long edge)` pixels per point, because Claude reads screens best at about 1080p and accepts at most 2576 pixels on the long edge. Each mapping line states its scale.

## Wire protocol

- One request per connection.
- The client writes a JSON `Request` and shuts down its write side.
- The agent replies with a JSON `Response` and closes the connection.
- The agent runs commands one at a time, so a slow `run` delays everything else.
- The client forwards any command it doesn't handle itself to the agent, so the agent's `displays` (JSON display list) and `inputs` commands are reachable from the CLI too.

## Screen Sharing client

- Speaks Apple's RFB variant (`RFB 003.889`) with Apple Diffie-Hellman auth (security type 30), as Screen Sharing.app does. Modular exponentiation is implemented in the package; credentials are AES-ECB encrypted with the MD5 of the shared secret.
- Asks for a session for the named user instead of attaching to the console. When the user has no session, the server logs them in before it answers.
- Requests 32-bit raw pixels only; any other encoding is an error.
- The framebuffer covers the union of all displays at one scale, which is how points map to pixels.
- An attached viewer also turns on rendering of Metal content in a switched-out session.

## Input

- Events are posted from a `.combinedSessionState` event source to `.cgSessionEventTap`, so they reach the stage session while it is switched out.
- The pointer is never warped, so the console user's cursor stays put.
- Each press in a double or triple click carries its click count, so apps see a real multi-click.
- Window listing and placement use Accessibility, so nothing needs the Automation permission, whose prompts can't be answered in a switched-out session.

## Input settings

Keyboards, mice and trackpads are shared by every session, and each session writes its account's input settings to them when it starts or a device reconnects. Stage accounts get a copy of yours so their logins don't reset your devices:

| Copied | Hosts |
| --- | --- |
| Global-domain keys starting with `com.apple.keyboard.`, `com.apple.mouse.`, `com.apple.trackpad.`, `com.apple.scrollwheel.`, `com.apple.swipescrolldirection`, `KeyRepeat`, `InitialKeyRepeat` | Any host and current host |
| All of `com.apple.AppleMultitouchTrackpad`, `com.apple.driver.AppleBluetoothMultitouch.trackpad`, `com.apple.AppleMultitouchMouse`, `com.apple.driver.AppleBluetoothMultitouch.mouse` | Any host and current host |

- Logged-out accounts: `account.sh` runs the agent as the stage account with `--write-inputs HOME` to write the preference files directly.
- Logged-in accounts: the agent's `inputs` command applies them through `cfprefsd`.
- The digest of each account's last copy is kept in your `net.johnsolo.stagehand` defaults under `inputs.<user>`.
- Before every agent command except `update`, the client compares a SHA-256 of your current settings with that digest and sends them again if they differ.
- `login` refuses if your settings changed since the last copy, because the stage login would write the old ones back to the shared devices.

## Notification banners

Do Not Disturb holds back most notifications, but System Settings notices still show and stay until dismissed. `dismiss` (and every `login`) drags from 200 points left of the main display's right edge to the edge, 90 points down, and stops once a swipe changes less than about 1% of the top-right 400x300 area.

## Swift library

Add the package and depend on the `StagehandShared` product. Every call names its account.

```swift
import StagehandShared

let response = try await Stagehand.send("click", ["600,400"], user: "bench")
if !response.ok { print(response.output) }

let (png, mapping) = try await Stagehand.shot(user: "bench", scale: 1)

for try await jpeg in Stagehand.stream(user: "bench", scale: 1, fps: 4) {
  // use the frame; break to stop the stream
}
```

### `Stagehand`

| API | Returns | Notes |
| --- | --- | --- |
| `send(_ command:, _ args: = [], user:, timeout: = 90)` | `Response` | One agent command. A failed command comes back with `ok == false`, not as a throw. Cancelling the task closes the connection |
| `users()` | `[String]` | Stage accounts |
| `create(user:)` | `String` | Same as `stagehand create` |
| `setup(user:)` | `String` | Same as `stagehand setup` |
| `delete(user:)` | `String` | Same as `stagehand delete` |
| `login(user:, timeout: = 60)` | `String` | Same as `stagehand login` |
| `logout(user:, timeout: = 60)` | `String` | Same as `stagehand logout` |
| `displays(user:)` | `[Display]` | Stage displays in global points |
| `shot(user:, region: = nil, scale: = nil)` | `(png: Data, mapping: String)` | `scale` is pixels per point; `nil` keeps the display's own scale |
| `stream(user:, scale: = 1, fps: = 4)` | `AsyncThrowingStream<Data, Error>` | JPEG frames until you stop iterating |
| `dismissBanners(user:, limit: = 30)` | `Int` | Number of banners swiped away |
| `syncInputs(user:)` | `Void` | Sends your input settings if they changed |

### `ScreenSharing`

| API | Notes |
| --- | --- |
| `storePassword(user:, password: = nil)` | Without a password, `security` prompts on the terminal; with one, it goes to `security -i` on stdin |
| `password(user:)` | Reads the stored password |
| `forgetPassword(user:)` | Deletes the keychain item |
| `attach(user:, password:)` | Returns a `Viewer` attached to the user's session, logging the user in if needed (can take up to a minute) |

### `Viewer` and `Canvas`

| API | Notes |
| --- | --- |
| `Viewer.width`, `Viewer.height` | Framebuffer size in pixels |
| `Viewer.capture(x:y:width:height:timeout: = 15)` | Full capture of a pixel region into a `Canvas` |
| `Viewer.request(_ canvas:, incremental:)` | Asks for a framebuffer update; an incremental request is answered only once something in the region changes |
| `Viewer.readable(within:)` | Polls the connection |
| `Viewer.applyUpdate(_ canvas: inout)` | Reads one update into the canvas and returns the number of pixels it covered |
| `Canvas.bytes` | BGRX, 4 bytes per pixel |
| `Canvas.image` | `CGImage` in sRGB |

Releasing the `Viewer` closes the connection, which detaches it.

### Other types

| Type | Members |
| --- | --- |
| `Request` | `command: String`, `args: [String]` |
| `Response` | `ok: Bool`, `output: String` |
| `Display` | `id: UInt32`, `frame: CGRect`, `main: Bool` |
| `InputSettings` | `snapshot()`, `digest(_:)`, `apply(_:)`, `write(_:home:owner:)` |
| `StagehandError` | `.noAgent(path:reason:)`, `.noAnswer`, `.timedOut(seconds:)`, `.refused(String)`, `.screenSharing(String)` |
| `sharedRoot` | `"/Users/Shared/stagehand"` |
| `socketPath(_ user:)` | `"/Users/Shared/stagehand/<user>/agent.sock"` |

## Security

### Socket

- `build.sh` creates `/Users/Shared/stagehand` and its `drop` folder owned by your account with mode 755.
- `account.sh setup`, run as root, gives each stage account a folder there that only that account can write, so no other account can put a socket where its agent's should be.
- It starts the agent with `--allow-uid` set to the uid that ran sudo.
- The agent makes the socket mode 0666, reads each connection's peer uid with `getpeereid`, and closes any connection from another uid before reading it, logging the refusal.

### Passwords

- Stage passwords stay in your login keychain (service `stagehand-vnc`), readable without a prompt only by `/usr/bin/security`, which the client runs to fetch them. `account.sh` reads them with `sudo -u <you> security find-generic-password`.
- They go to `security` and `dscl` on stdin, never in a command line.
- They go over the network only to Screen Sharing on 127.0.0.1, encrypted with the session's Diffie-Hellman key.

### Accounts

- Root steps run through `sudo` in the terminal that ran the command, so a person types the password. The MCP server never runs them; its account tools only return the command.
- `account.sh` and the client both require account names matching `[a-z_][a-z0-9_]{0,30}`, and `account.sh` refuses your own account name.
- `account.sh setup` does everything inside the stage account's home as that account (`sudo -u`), so a link the account planted there can't aim a root write at another file.
- A `create` that fails after the account exists deletes the account again.
- `--user` and the MCP `user` argument must name an existing stage account.
- `delete` refuses accounts without a stagehand folder, and refuses if the session is still running 15 seconds after logout.
- Stage accounts are admin accounts in the Screen Sharing access group, so Screen Sharing must stay enabled on the Mac.
- `run` executes any shell command as the stage user, and the agent holds that session's Accessibility permission.

### Other

- Captures come over Screen Sharing from your account, so the agent needs no Screen Recording permission. Screenshots stay in your account and are never written to the shared folder.
- `update` installs the published agent only if it meets the running agent's designated code requirement (same bundle id and signer) under strict validation. Anything else would lose the Accessibility grant or be someone else's code.
- `install` stages the bundle in `/Users/Shared/stagehand/drop`, which every local account can read, and removes it once the agent has its own copy or the command fails. The agent standardizes the path so `Foo.app/Contents/..` can't name `~/Applications` itself.

## Files and paths

| Path | Account | Contents |
| --- | --- | --- |
| `~/.local/bin/stagehand` | You | Client |
| `/Users/Shared/stagehand/StagehandAgent.app` | You (published) | Agent copied into stage accounts |
| `/Users/Shared/stagehand/account.sh` | You (published) | Root script |
| `/Users/Shared/stagehand/drop/` | You | Apps in transit for `install` |
| `/Users/Shared/stagehand/USER/agent.sock` | Stage | Agent socket |
| `~/Applications/StagehandAgent.app` | Stage | Installed agent |
| `~/Library/LaunchAgents/net.johnsolo.stagehand.agent.plist` | Stage | LaunchAgent |
| `~/Library/Logs/stagehand-agent.log` | Stage | Agent log |
| Login keychain, service `stagehand-vnc` | You | Stage passwords |
| Defaults domain `net.johnsolo.stagehand` | You | Input settings digests |

## Troubleshooting

| Message | Meaning |
| --- | --- |
| `no agent at ...; log the stage account in with stagehand login` | The stage account is logged out or not set up |
| `the agent closed the connection without an answer (wrong uid? ...)` | The agent serves a different uid; check its log |
| `pick a stage account with --user: ...` | More than one stage account exists |
| `connect to Screen Sharing on 127.0.0.1:5900: ...` | Turn on Screen Sharing in System Settings > General > Sharing |
| `Screen Sharing refused the password for USER` | Store it again with `stagehand password USER` |
| `no keychain item stagehand-vnc for USER` | Run `stagehand password USER` |
| `... is not on any display; coordinates are points, not screenshot pixels` | Convert screenshot pixels with the mapping `shot` prints |
| `displays at different scales aren't supported` | Captures need every display at one scale |
| `Setup Assistant is waiting in that session` | The LaunchAgent won't start until Setup Assistant is done |
| `your keyboard, mouse or trackpad settings changed since USER got its copy` | Run `stagehand setup USER` before `login` |
| `timed out after 60 seconds and was killed` | Run long `run` commands in the background with `nohup` |
| `... is not signed like the running agent` | The published agent was signed by a different identity |
| `USER's agent did not come back` (from `build.sh`) | See `~/Library/Logs/stagehand-agent.log` in that account |
