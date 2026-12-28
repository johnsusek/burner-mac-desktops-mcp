# Architecture

## Components

```
your account                                burner account (background GUI session)
------------                                --------------------------------------
burner --- JSON over a Unix socket ----> BurnerAgent (LaunchAgent, Accessibility)
    |         /Users/Shared/burner/        posts CGEvents at the session tap
    |         <user>/agent.sock               NSWorkspace, AX windows, zsh
    |
    +-------- Apple RFB on 127.0.0.1:5900 -> Screen Sharing server
              (login, shot, stream)           creates or attaches to the session
```

| Component | Runs as | Role |
| --- | --- | --- |
| `burner` (`Sources/burner`) | Your account | CLI and, as `burner mcp`, a stdio MCP server. Handles account, session and capture commands itself and forwards the rest to the agent |
| `BurnerAgent` (`Sources/BurnerAgent`) | Each burner account, in its GUI session | Background app (`LSUIElement`). Serves one uid on a Unix socket and runs input, app, window and shell commands |
| `BurnerCore` (`Sources/BurnerCore`) | Linked into both programs | Socket protocol, coordinates, command limits and input settings |
| `BurnerShared` (`Sources/BurnerShared`) | Linked into the client and other Swift apps | Socket client, account management, Screen Sharing and captures |
| `account.sh` | Root, through sudo | Root half of `create`, `setup` and `delete` |
| `scripts/bundle.sh` | Your account | Builds and signs `BurnerAgent.app` with the client and `account.sh` inside |

The Swift package exposes one product, the `BurnerShared` library. The `burner` and `BurnerAgent` executables are package targets.

## Build

`scripts/bundle.sh` makes one signed `BurnerAgent.app`, with the agent in `Contents/MacOS`, the client in `Contents/Helpers/burner` and `account.sh` in `Contents/Resources`. It signs with `$BURNER_IDENTITY` or the first Developer ID Application identity in the keychain. `build.sh` puts the app in `~/.local/libexec/burner` and links the client at `~/.local/bin/burner`; the Homebrew cask keeps it in the Caskroom and links the client in Homebrew's `bin`.

`BurnerAgentBuild` in the app's `Info.plist` is a hash of the agent executable, `Agent/Info.plist`, `Agent/AppIcon.icon` and the signing identity, so a build that changes only the client doesn't restart any agent.

## Install and update

The client installs the rest from the app it runs inside:

- `create`, `setup` and `delete` copy `account.sh` to `/usr/local/libexec/burner` through `sudo` when it differs from the installed copy, owned by root with mode 755 and without the quarantine flag. They run `account.sh prepare` when the shared folder isn't set up yet.
- `create`, `setup`, `mcp` at launch (once a burner account exists) and every session command except `logout`, `tunnel` and `vnc` publish the app to `/Users/Shared/burner/owner-files` when its `BurnerAgentBuild` differs from the published one. The copy drops the quarantine flag, because Gatekeeper would otherwise hold the agent behind a dialog in a session nobody sees.
- The first time a client process uses an account, it asks the agent for its build and runs `update` if that isn't the published one. An upgrade therefore leaves accounts alone until someone uses them.

## Release

`scripts/release.sh X.Y.Z` runs on the maintainer's Mac. It sets the version in `Agent/Info.plist`, builds a universal app, notarizes and staples it, then commits, tags and pushes. It publishes the zip and a checksum as a GitHub release and writes `scripts/burner.rb` with the new version and checksum to the `johnsusek/tap` cask. `--no-publish` stops once the zip and cask are built.

It needs release notes committed at `docs/releases/X.Y.Z.md`, a Developer ID Application identity in the keychain, `gh` logged in, and notary credentials saved with `xcrun notarytool store-credentials`, in the profile `NOTARY_PROFILE` names (`SafariPilot` by default).

## Command reference

```
burner <command> [USER] [args]
```

- `USER` comes right after the command, as in `burner shot bench --1x`. It can be left out while exactly one burner account exists.
- A first argument that matches a burner account's name is always read as `USER`. If the text, app or command you pass is itself an account's name, give `USER` as well: `burner type bench bench` types "bench".
- `-h`, `--help` or `help` print usage and exit with status 2.
- `version` or `--version` prints burner's version.
- Errors print `burner: <message>` on stderr and exit with status 1.

### Account commands

These run in your account and work while the burner account is logged out. `create`, `setup` and `delete` always need `USER`.

| Command | Behavior |
| --- | --- |
| `users [--status]` | Lists GUI session, agent status and MCP claim for each burner account. Use `--status` for tab-separated output. |
| `create USER [--admin]` | Makes, sets up and logs in a new burner account (sudo in the terminal). Refuses until BurnerAgent has Accessibility. `--admin` makes an admin account, for apps that install helpers or packages |
| `setup USER` | Reinstalls the agent and input settings in a burner account, then logs it in (sudo in the terminal) |
| `delete USER` | Logs out and deletes a burner account and its home folder (sudo in the terminal) |

`USER` must match `[a-z_][a-z0-9_]{0,30}` and cannot be the account running burner.

`users --status` writes four tab-separated fields per account: the short account name, GUI session (`present` or `absent`), agent status (`ready` or `unavailable`) and MCP claim (`free` or `claimed`).

### Session commands

| Command | Behavior |
| --- | --- |
| `login` | Logs the burner account in over Screen Sharing and waits up to 60 s for its agent, then dismisses notices until none has come for 8 s (30 s at most) and closes every window, since login items reopen their welcome windows. If the GUI session already exists, waits for its agent and dismisses the notices on screen. Stops with instructions if BurnerAgent lacks Accessibility. One approval covers every burner account. |
| `logout` | The agent asks every regular app except Finder to quit, force-quits what is left after 10 s, then sends "really log out" to the session's own `loginwindow`. The client waits up to 60 s for the session to end |
| `tunnel` | Prints `ssh -N -L 5901:127.0.0.1:5900 YOU@HOST.local`, which forwards `localhost:5901` to Screen Sharing. Needs Remote Login on. Run it here or on another Mac |
| `vnc` | Prints `vnc://USER@localhost:5901`, the burner account's Screen Sharing URL through `tunnel`, since Screen Sharing.app won't connect to its own Mac. Choose "Log in as yourself" and use the password from `security find-generic-password -s burner-vnc -a USER -w` |
| `update` | The agent copies the published `BurnerAgent.app`, verifies its code signature, replaces itself and exits; launchd restarts it |
| `display` | Prints the burner user, whether the agent may post events (Accessibility), and each active display's origin, size in points and scale |

### Capture commands

| Command | Behavior |
| --- | --- |
| `shot [x,y,w,h] [--1x] [--out FILE]` | Captures the main display, or a region that fits on one display, as PNG. Native scale by default, one pixel per point with `--1x`. Writes to `FILE` or `$TMPDIR/burner-shot-<ms>.png`, prints the path on stdout and the pixel-to-point mapping on stderr |
| `stream [--count N] [--out DIR]` | Saves `N` (default 4) live JPEG frames of the main display at one pixel per point, about 4 per second, as `frame-0001.jpg`, `frame-0002.jpg`... in `DIR` or `$TMPDIR/burner-stream-<s>`. Prints each path as it is written. Frames keep coming while the screen is unchanged |
| `dismiss` | Closes every notification banner and stack on the burner screen. Prints how many went |

### Input commands

| Command | Behavior |
| --- | --- |
| `move X,Y` | Moves the pointer |
| `glide X,Y X,Y` | Moves from the first point to the second along an eased path (smoothstep, a step about every 6 points, at least 10 steps) |
| `drag X,Y X,Y` | Like `glide`, holding the left button down |
| `click X,Y [COUNT]` | Left click; `COUNT` 1 to 3 for double and triple clicks |
| `rightclick X,Y [COUNT]` | Right click; `COUNT` 1 to 3 |
| `scroll X,Y LINES` | Scrolls by lines at a point; `LINES` from -500 to 500, negative scrolls content down |
| `pointer X,Y` | Moves the pointer and prints `requested X,Y read X,Y`, to check that events reach the session |
| `key KEY [cmd] [shift] [option] [ctrl]` | Presses a key, with modifiers pressed and released as real keys. `KEY` is a character, found through the burner account's keyboard layout, or `return`, `tab`, `space`, `delete`, `forwarddelete`, `escape`, `left`, `right`, `up`, `down`, `home`, `end`, `pageup`, `pagedown` or `f1` to `f20`. Letters ignore case, and a character such as `?` adds shift itself |
| `type TEXT` | Types text as Unicode key events; newlines go as Return (key 36) and tabs as Tab (key 48) |

### App and window commands

| Command | Behavior |
| --- | --- |
| `open TARGET` | Opens a URL, a file path (`~` expanded), a bundle id or an app name, tried in that order. A file in your home folder, which burner accounts can't read, opens as a copy in the burner account's temporary folder |
| `activate APP` | Brings a running app (by name or bundle id) to the front |
| `close` | Closes every app's windows, menu-bar apps' too, leaving the apps running |
| `windows [APP]` | Lists windows of every regular app, or of one app, as `App [index] x,y,w,h "title"` |
| `elements [APP]` | Lists what the front app, or a running app by name or bundle id, shows, as an indented tree (see [Elements](#elements)) |
| `press REF` | Presses an element of the last list. An element with no press action is selected, as a row is, or focused, as a field is |
| `place APP x,y,w,h [INDEX]` | Moves and resizes an app's window (default index 0) |
| `install APP` | Copies a local `.app` into the burner account's `~/Applications`, quitting running copies first, and launches it |
| `run COMMAND...` | Runs the arguments, joined by spaces, with `/bin/zsh -c` in the burner GUI session. Prints combined stdout and stderr. A non-zero exit prints `exit N` and the output, and the client exits 1 |

`open` resolves app names by bundle id, then by a running app's name, then by looking for `NAME.app` in `/Applications`, `/Applications/Utilities`, `/System/Applications`, `/System/Applications/Utilities` and `~/Applications`.

### Limits and special cases

- `open` and `install` detect `Electron Framework.framework` and launch Electron apps with `--disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-features=CalculateNativeWinOcclusion`, because Chromium stops painting windows it believes are hidden. If the app was already running, the output says to quit and reopen it to get the flags.
- `run` kills a command, with its whole process group, after 60 seconds. Start long-running work with `nohup COMMAND > LOG 2>&1 &`. Output goes to a temp file instead of a pipe, so background children don't block the agent.
- The agent runs one command at a time, so a slow `run` delays every other command.
- The client waits up to 90 seconds for an answer.
- `login` refuses if your input settings changed since the burner account's last copy (see [Input settings](#input-settings)). Run `burner setup USER` first.
- `login` and `create` read your Night Shift, True Tone and auto-brightness settings before the login and put them back after it (see [Display settings](#display-settings)).

## Coordinates and captures

- CLI coordinates are global points, not screenshot pixels. The MCP pointer tools take pixels instead (see [MCP server](#mcp-server)).
- Every `X,Y` must lie on a display. An off-screen point is an error instead of a click pinned to the screen's edge.
- Each number must be finite, and `w` and `h` must be positive.
- A `shot` region must fit inside one display.
- `shot` prints a mapping on stderr that converts PNG pixels back to points, in this form:

```
pixel px,py is point 0 + px/2, 0 + py/2
```

| Capture | Format | Scale | Area |
| --- | --- | --- | --- |
| `shot` | PNG | Display scale, or 1x with `--1x` | Main display or region |
| `stream` | JPEG, quality 0.6 | 1x | Main display |

## Account setup

`burner create USER [--admin]`:

- Refuses unless the published agent has Accessibility, which it checks by opening the agent with `--check-access` through LaunchServices, so the grant read is the agent's own
- Generates a random 24-character password and stores it in your login keychain (service `burner-vnc`, account `USER`)
- Runs `sudo account.sh create` in the current terminal, where you type your password. Without a controlling terminal the command refuses before doing anything
- Creates a standard account with `sysadminctl` (an admin account with `--admin`), sets its password, creates its home folder, and adds it to the `com.apple.access_screensharing` and `burneraccounts` groups (creating the second if needed)
- Pre-writes `com.apple.SetupAssistant` keys and `~/.skipbuddy` as the new account, so the first login skips Setup Assistant
- Writes `com.apple.WindowManager` (no desktop widgets) the same way
- Copies your `CBUser-<uuid>` entry in root's `com.apple.CoreBrightness` preferences to the new account's, so its first login puts your Night Shift and True Tone settings on the display instead of a new account's defaults
- Runs setup (below), logs the account in over Screen Sharing, and has the agent turn on Do Not Disturb by pressing ctrl-option-cmd-D until the menu bar shows its Focus item, then empty the Dock (which fills itself in on its first launch, so it can't be set beforehand), restart it until it stays empty and set a black wallpaper
- Removes the keychain item again if `account.sh` fails

`account.sh setup`:

| Step | Detail |
| --- | --- |
| Socket folder | Makes `/Users/Shared/burner/USER`, owned by the burner account, mode 755 |
| Agent | Copies `BurnerAgent.app` into `~USER/Applications` |
| LaunchAgent | `~USER/Library/LaunchAgents/net.johnsolo.burner.agent.plist`: Aqua sessions only, `RunAtLoad`, `KeepAlive`, `--allow-uid <your uid>`, stderr to `~/Library/Logs/burner-agent.log` |
| Screen saver | `idleTime 0` in the per-host `com.apple.screensaver` prefs |
| Do Not Disturb shortcut | Binds symbolic hotkey 175 to ctrl-option-cmd-D |
| Input settings | Copies your keyboard, mouse and trackpad preferences into the account's preference files |

`burner delete USER` logs the account out first if its agent answers. `account.sh delete` then waits up to 15 seconds for the session to end, removes the account from the Screen Sharing and `burneraccounts` groups, and runs `sysadminctl -deleteUser`. After that it removes what `sysadminctl` leaves behind:

| Leftover | Where |
| --- | --- |
| Background processes | Anything still running as the account's uid, and its launchd user domain |
| Shared folder | `/Users/Shared/burner/USER` |
| Recent users | The account's name in `RecentUsers` of `/Library/Preferences/com.apple.loginwindow` |

The client deletes the keychain item last.

## MCP server

`burner mcp` (`Sources/burner/MCP`) uses the official Swift SDK (`modelcontextprotocol/swift-sdk`) over stdio. Tool calls go through the same code as the CLI (`Sources/burner/Commands/Forward.swift`): input settings sync before each agent command, `install` stages the app in the shared folder, and a refusal from the agent (`ok: false`) is returned as a tool error.

| Tools | Arguments |
| --- | --- |
| `users` | none |
| `claim` | `user`, `take` |
| `release` | `user` (optional, the held account when left out) |
| `create`, `setup`, `delete` | `user` (required), and `admin` for `create`. Returns `burner <tool> <user>` for a terminal |
| `login`, `logout`, `update`, `display`, `dismiss`, `close` | none |
| `shot` | `x`, `y`, `width`, `height` (all or none, in pixels of the last image), `display`, `native` |
| `stream` | `display`, `count` 1 to 20, default 4 |
| `move`, `pointer` | `x`, `y` |
| `glide`, `drag` | `fromX`, `fromY`, `toX`, `toY` |
| `click`, `rightclick` | `x`, `y`, `count` 1 to 3 |
| `scroll` | `x`, `y`, `lines` -500 to 500 |
| `key` | `key`, `modifiers` (`cmd`, `shift`, `option`, `ctrl`) |
| `type` | `text` |
| `open` | `target` |
| `activate` | `app` |
| `windows`, `elements` | `app` (optional) |
| `press` | `ref` |
| `place` | `app`, `x`, `y`, `width`, `height`, `index` |
| `install` | `path` |
| `run` | `command` |
| `batch` | `actions`: a list of `{tool, input}`, where `tool` may also be `wait` with `seconds` up to 10 |

Every tool except `users` and the four account tools also takes `user`. Captures scale to `min(1, 1920 / long edge)` pixels per point, because Claude reads screens best at about 1080p and accepts at most 2576 pixels on the long edge.

The server keeps the last image each account's `shot` or `stream` returned (`Sources/burner/MCP/Images.swift`): its origin in points, its scale and its size. Pointer tools and `shot` regions take pixels in that image and the server converts them to points, because models misplace clicks when they do the conversion themselves. A pixel outside the image is refused. `pointer` converts the point it reads back into the same pixels.

Claims keep agents in different sessions off each other's accounts (`Sources/burner/MCP/Claims.swift`). Every tool that takes `user` claims the account before it runs, writing `~/Library/Application Support/burner/claims/USER.json` with the server's pid, working directory and the time, under an `flock` on `.lock` in that folder. A claim lapses when its pid is gone or after 15 minutes without a call. A tool refuses an account another live server holds; `claim` with `take` overwrites that claim. Without `user`, a tool uses the account its server holds, the only account, or the first free one with a GUI session, then the first free one. The first call that claims an account starts its reply with `claimed USER`. The CLI neither makes nor honors claims, and `users` reports them.

`batch` runs each step through the same tool definitions, filling in the batch's `user` where a step has none. A failed step ends the batch with a tool error that carries the output of the steps before it.

## Wire protocol

- One request per connection.
- The client writes a JSON `Request` and a newline, then shuts down its write side.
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

- Events are posted from a `.combinedSessionState` event source to `.cgSessionEventTap`, so they reach the burner session while it is switched out.
- The pointer is never warped, so the console user's cursor stays put.
- Each press in a double or triple click carries its click count, so apps see a real multi-click.
- Window listing and placement, `elements` and `press` use Accessibility, so nothing needs the Automation permission, whose prompts can't be answered in a switched-out session.

## Elements

`elements` reads an app's Accessibility tree and prints one element per line:

```
[78162] TextField "User" value="joe" focused 877,482,157,22
```

That is the ref, kind, label, value, state (`disabled`, `focused`, `selected`) and frame in points as `x,y,w,h`.

- Tables list only the rows on screen, and menus only while open. `press` a menu bar item, then call `elements` again to see its items.
- Scroll bars, rulers, separators, unlabeled containers and text that repeats the label around it are left out. Text over 200 characters is shortened.
- A password field shows no value.
- A list stops at 500 elements, 60 levels or 15 seconds, and its last line says so.
- Safari and Electron apps build a page's tree only once something reads it, so the first list of each app takes 1 to 1.5 seconds longer, and up to 5.5 in an Electron app. A page that loads slowly may need another call.
- Each list replaces the account's last one, and its refs don't repeat earlier ones. `press` refuses a ref from an older list, and an element whose kind or label has changed since.
- An app may not answer a press until the menu or dialog it opened closes. `press` waits 2 seconds, then says the app hasn't answered.

## Input settings

Keyboards, mice and trackpads are shared by every session, and each session writes its account's input settings to them when it starts or a device reconnects. Burner accounts get a copy of yours so their logins don't reset your devices:

| Copied | Hosts |
| --- | --- |
| Global-domain keys starting with `com.apple.keyboard.`, `com.apple.mouse.`, `com.apple.trackpad.`, `com.apple.scrollwheel.`, `com.apple.swipescrolldirection`, `KeyRepeat`, `InitialKeyRepeat` | Any host and current host |
| All of `com.apple.AppleMultitouchTrackpad`, `com.apple.driver.AppleBluetoothMultitouch.trackpad`, `com.apple.AppleMultitouchMouse`, `com.apple.driver.AppleBluetoothMultitouch.mouse` | Any host and current host |

- Logged-out accounts: `account.sh` runs the agent as the burner account with `--write-inputs HOME` to write the preference files directly, then stops the account's `cfprefsd`, which would otherwise write its older copy over them at login.
- Logged-in accounts: the agent's `inputs` command applies them through `cfprefsd`.
- The digest of each account's last copy is kept in your `net.johnsolo.burner` defaults under `inputs.<user>`.
- Before every agent command except `update`, the client compares a SHA-256 of your current settings with that digest and sends them again if they differ.
- `login` refuses if your settings changed since the last copy, because the burner login would write the old ones back to the shared devices.

## Display settings

After a burner login, the Mac's console user is the burner account: loginwindow sets `State:/Users/ConsoleUser` on every login, including Screen Sharing ones, and root can't set it back because only loginwindow and logind hold the entitlement to write that key. `corebrightnessd` stores Night Shift, True Tone and auto-brightness per account and loads the console user's profile, so a login would leave a new account's defaults on your display.

- Before the login, the client reads the values in effect through the private CoreBrightness clients (`CBBlueLightClient`, `CBTrueToneClient`, `BrightnessSystemClient`). For Night Shift that is the mode, schedule, strength and whether it is on.
- During the login, the client checks them every 50 ms and writes them into the profile the daemon uses by then whenever they differ. Once the account's agent answers, it reads them again to check they held.
- The login output says `kept Night Shift, True Tone and auto-brightness`, or `could not keep` them with the reason. The login continues either way.
- Changes you make in System Settings while a burner account is the console user are saved to that account's profile.
- Other daemons that follow the console user, such as `sharingd` (AirDrop, Handoff) and `bluetoothd`, are not handled.

## Notification banners

Do Not Disturb holds back most notifications, but System Settings notices (background items, added extensions) still show and stay until dismissed. Restarting NotificationCenter brings them all back, so the agent closes them instead: `dismiss` walks NotificationCenter's Accessibility tree and performs the custom action described as "Clear All" on each stack and "Close" on each banner, repeating every 300 ms until none is left. The notices keep arriving for a while after login, so `login` asks the agent every second, and stops after 30 seconds or once 8 seconds pass with no notice. `login` on a session that already exists dismisses once. A new account's first login brings its notices later, so `create` always checks the full 30 seconds, and turns on Do Not Disturb and bares the desktop before it starts.

## Swift library

Add the package and depend on the `BurnerShared` product. Every call names its account.

```swift
import BurnerShared

let response = try await Burner.send("click", ["600,400"], user: "bench")
if !response.ok { print(response.output) }

let (png, mapping) = try await Burner.shot(user: "bench", scale: 1)

for try await jpeg in Burner.stream(user: "bench", scale: 1, fps: 4) {
  // use the frame; break to stop the stream
}
```

### `Burner`

| API | Returns | Notes |
| --- | --- | --- |
| `send(_ command:, _ args: = [], user:, timeout: = 90)` | `Response` | One agent command. A failed command comes back with `ok == false`, not as a throw. Cancelling the task closes the connection |
| `users()` | `[String]` | Burner accounts |
| `create(user:admin:)` | `String` | Same as `burner create` |
| `setup(user:)` | `String` | Same as `burner setup` |
| `delete(user:)` | `String` | Same as `burner delete` |
| `login(user:, timeout: = 60)` | `String` | Same as `burner login` |
| `logout(user:, timeout: = 60)` | `String` | Same as `burner logout` |
| `displays(user:)` | `[Display]` | Burner displays in global points |
| `shot(user:, region: = nil, scale: = nil)` | `(png: Data, mapping: String)` | `scale` is pixels per point; `nil` keeps the display's own scale |
| `stream(user:, scale: = 1, fps: = 4)` | `AsyncThrowingStream<Data, Error>` | JPEG frames until you stop iterating |
| `dismissNotices(user:, duration: = 0, quiet: = .infinity)` | `Int` | Number of notices and stacks closed |
| `syncInputs(user:)` | `Void` | Sends your input settings if they changed |

### `ScreenSharing`

| API | Notes |
| --- | --- |
| `storePassword(user:, password:)` | Sends the password to `security -i` on stdin |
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
| `BurnerError` | `.noAgent(path:reason:)`, `.noAnswer`, `.timedOut(seconds:)`, `.refused(String)`, `.screenSharing(String)` |
| `sharedRoot` | `"/Users/Shared/burner"` |
| `ownerFiles` | `"/Users/Shared/burner/owner-files"` |
| `socketPath(_ user:)` | `"/Users/Shared/burner/<user>/agent.sock"` |

## Security

### Socket

- `account.sh` makes `/Users/Shared/burner` belong to root, mode 755, before every action (and the client runs `sudo account.sh prepare` when it doesn't yet). Nobody else can put an entry there, so no one can plant a link where root later makes an account's folder, and because `/Users/Shared` is sticky, no one but root can swap the folder itself. A shared folder root doesn't own is moved aside rather than adopted, and ACLs come off it, `owner-files` and each account's folder.
- Inside it, `owner-files` belongs to your account and holds the published agent and the `drop` folder.
- `account.sh setup` gives each burner account a folder in the shared folder that only that account can write, so no other account can put a socket where its agent's should be.
- It starts the agent with `--allow-uid` set to the uid that ran sudo.
- The agent makes the socket mode 0666, reads each connection's peer uid with `getpeereid`, and closes any connection from another uid before reading it, logging the refusal.
- The client checks the socket's peer uid the same way and sends nothing unless it is the burner account's.

### Passwords

- Burner passwords stay in your login keychain (service `burner-vnc`), readable without a prompt only by `/usr/bin/security`, which the client runs to fetch them. `account.sh` reads them with `sudo -u <you> security find-generic-password`.
- Apple DH auth doesn't authenticate the server, so the client sends a password to 127.0.0.1:5900 only while launchd holds that port for Screen Sharing. With Screen Sharing off, any account could listen there.
- They go to `security` and `dscl` on stdin, never in a command line.
- They go over the network only to Screen Sharing on 127.0.0.1, encrypted with the session's Diffie-Hellman key.

### Accounts

- Root steps run through `sudo` in the terminal that ran the command, so a person types the password. The prompt names burner, the action and the account. `burner` refuses to run as root itself, apart from `version` and help. The MCP server never runs them; its account tools only return the command.
- `sudo` runs `/usr/local/libexec/burner/account.sh`, which only root can change. Before running it, the client checks that the script and every folder above it belong to root and that neither group nor others can write them, and refuses otherwise.
- `account.sh` and the client both require account names matching `[a-z_][a-z0-9_]{0,30}`, and `account.sh` refuses your own account name.
- `account.sh` writes inside a burner account's home only as that account (`sudo -u`), so a link the account planted there can't aim a root write at another file.
- A `create` that fails after the account exists deletes the account again.
- The CLI's `USER` and the MCP `user` argument must name an existing burner account.
- `setup` and `delete` refuse accounts outside the `burneraccounts` group, which only `create` adds to. `delete` also refuses if the session is still running 15 seconds after logout.
- A burner account's primary group is `burneraccounts`, not `staff`, so it can't enter your home folder (mode 750, group `staff`) or write folders that are group-writable by `staff`, such as Homebrew's.
- Burner accounts are in the Screen Sharing access group, so Screen Sharing must stay enabled on the Mac.
- `run` executes any shell command as the burner user, and the agent holds that session's Accessibility permission.

### Other

- Captures come over Screen Sharing from your account, so the agent needs no Screen Recording permission. Screenshots stay in your account and are never written to the shared folder.
- `update` installs the published agent only if it meets the running agent's designated code requirement (same bundle id and signer) under strict validation. Anything else would lose the Accessibility grant or be someone else's code.
- `install`, and `open` given a file in your home folder, stage it in `/Users/Shared/burner/owner-files/drop`, which every local account can read, and remove it once the agent has its own copy (in `~/Applications` or under `$TMPDIR/burner-open`) or the command fails. The agent standardizes the path so `Foo.app/Contents/..` can't name `~/Applications` itself.

## Files and paths

| Path | Account | Contents |
| --- | --- | --- |
| `~/.local/libexec/burner/BurnerAgent.app` | You | The app, when built from source |
| `~/.local/bin/burner` | You | Link to the client in it |
| `/usr/local/libexec/burner/account.sh` | Root | Root script |
| `/Users/Shared/burner/` | Root | Shared folder |
| `/Users/Shared/burner/owner-files/BurnerAgent.app` | You (published) | Agent copied into burner accounts |
| `/Users/Shared/burner/owner-files/drop/` | You | Files in transit for `install` and `open` |
| `/Users/Shared/burner/USER/agent.sock` | Burner | Agent socket |
| `~/Applications/BurnerAgent.app` | Burner | Installed agent |
| `~/Library/LaunchAgents/net.johnsolo.burner.agent.plist` | Burner | LaunchAgent |
| `~/Library/Logs/burner-agent.log` | Burner | Agent log |
| Login keychain, service `burner-vnc` | You | Burner passwords |
| Defaults domain `net.johnsolo.burner` | You | Input settings digests |

## Troubleshooting

| Message | Meaning |
| --- | --- |
| `no agent at ...; log the burner account in with burner login` | The burner account is logged out or not set up |
| `the agent closed the connection without an answer (wrong uid? ...)` | The agent serves a different uid; check its log |
| `name one of the burner accounts: ...` | More than one burner account exists and the command didn't name one |
| `Screen Sharing is off` or `connect to Screen Sharing on 127.0.0.1:5900: ...` | Turn on Screen Sharing in System Settings > General > Sharing |
| `... is served by uid N, not by USER` | Something other than the burner account's agent made its socket |
| `Screen Sharing refused the password for USER` | The stored password no longer matches the account; delete the account and create it again |
| `no keychain item burner-vnc for USER` | The account's password is gone from your keychain; delete the account and create it again |
| `... is not on any display; coordinates are points, not screenshot pixels` | Convert screenshot pixels with the mapping `shot` prints |
| `displays at different scales aren't supported` | Captures need every display at one scale |
| `Setup Assistant is waiting in that session` | The LaunchAgent won't start until Setup Assistant is done |
| `your keyboard, mouse or trackpad settings changed since USER got its copy` | Run `burner setup USER` before `login` |
| `could not keep Night Shift, True Tone and auto-brightness (...)` | A CoreBrightness call failed on this macOS; set them again in System Settings > Displays |
| `timed out after 60 seconds and was killed` | Run long `run` commands in the background with `nohup` |
| `... is not signed like the running agent` | The published agent was signed by a different identity |
| `couldn't update USER's agent: ...` | Run `burner setup USER` to reinstall it. `~/Library/Logs/burner-agent.log` in that account may say why |
