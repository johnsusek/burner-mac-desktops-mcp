# stagehand

stagehand drives the GUI session of a second macOS account from your own. A "stage" account has its own GUI session next to yours, started by `stagehand login` with no fast user switching, and the `stagehand` command takes screenshots, sends pointer and key events, places windows and runs shell commands on the stage account's screen. Your own screen, pointer and focused app are never touched, so UI checks and screenshot runs can happen while you keep working.

A small agent app runs in the stage account's session and answers `stagehand` over a Unix socket in `/Users/Shared/stagehand`. Events go in at the session event tap, which reaches the stage session even when it is switched out, and the agent never warps the pointer of whoever is at the console.

## Requirements

- macOS 15 or later, and a Swift 6 toolchain (Xcode 16 or later).
- A second user account to act as the stage account.
- A Developer ID Application signing identity in your keychain. The agent's Accessibility and Screen Recording grants are tied to its signature, so each build has to be signed by the same identity for the grants to survive an update. `build.sh` uses the first Developer ID Application identity it finds; set `STAGEHAND_IDENTITY` to pick another.
- In the stage account, StagehandAgent needs Accessibility (to post events and move windows) and Screen Recording (for `shot` and `stream`).
- Screen Sharing turned on in System Settings > General > Sharing, with the stage account allowed to connect.

## Install

1. Create the stage account and log into it once, then switch back to your own account.
2. In your account, run `./build.sh`. It builds and signs both programs, installs the client to `~/.local/bin/stagehand`, and publishes the agent and `install.sh` to `/Users/Shared/stagehand`.
3. Switch to the stage account, open Terminal there, and run `/Users/Shared/stagehand/install.sh`. It copies the agent to the stage account's `~/Applications` and installs a LaunchAgent that starts it at every login.
4. Still in the stage account, allow StagehandAgent under System Settings > Privacy & Security > Accessibility and Screen Recording, then switch back.
5. In your account, run `stagehand password STAGEUSER` and enter the stage account's password, which goes into your login keychain for `login` and the renderer wake.
6. Check it with `stagehand display`.

After you change stagehand, run `./build.sh` again. The running agent replaces itself with the new build, so you don't need to visit the stage account. `install.sh` only needs another run if the LaunchAgent changes.

## Login and logout

`stagehand login` connects to the local Screen Sharing server as the stage account. When that account is logged out, Screen Sharing logs it in and the new session runs beside yours like a fast-user-switching one. The command returns once the agent in that session answers. `stagehand logout` quits every app in the stage session, force-quits any still open after 10 seconds (unsaved work in them is lost), then logs the account out. The agent logs to `~/Library/Logs/stagehand-agent.log` in the stage account.

## Renderer wake

A switched-out session renders Metal content (web pages, WebKit views, GPU-drawn terminals) blank until a Screen Sharing viewer has attached to it. The agent marks a wake as needed each time the stage session switches out, and before `shot` or `stream` the client connects to Screen Sharing as the stage account, pulls frames for 10 seconds and disconnects. Rendering then works until the session switches out again. A session started by `login` is already awake. After an agent update while switched out, the first shot wakes again, because the agent can't tell whether the session was woken before it started. `display` reports the state, and `stagehand wake` forces a wake.

## Commands

Coordinates are global points with the origin at the top left of the main display. A point off every display is refused, because the window server would move it to the nearest screen edge and click there. App names are a running app's name or its bundle id.

| Command | Does |
| --- | --- |
| `stagehand display` | Prints the stage user, whether the agent holds Accessibility and Screen Recording, whether a renderer wake is needed or how the last one went, and each display's origin, size in points and scale. |
| `stagehand shot [x,y,w,h] [--1x] [--out FILE]` | Captures the stage screen, or a region in points, as a PNG at the display's scale (one pixel per point with `--1x`); writes it to FILE or a temp file and prints the path. On stderr it prints the point each pixel maps to, such as `pixel px,py is point 100 + px/2, 40 + py/2`. A region has to fit on one display. |
| `stagehand stream [--count N] [--out DIR]` | Saves N frames (default 4) of the live view, JPEGs at one pixel per point and about 4 a second, to DIR or a temp folder and prints each path. |
| `stagehand move X,Y` | Moves the pointer. |
| `stagehand pointer X,Y` | Moves the pointer and prints where the stage session reads it back, to check that input reaches it. |
| `stagehand scroll X,Y LINES` | Scrolls by LINES (-500 to 500) at a point; negative scrolls the content down. |
| `stagehand glide X,Y X,Y` | Moves the pointer from one point to the other in eased steps, so hover menus open along the way. |
| `stagehand drag X,Y X,Y` | Glides with the left button held, for example to drag a window by its title bar. |
| `stagehand click X,Y [COUNT]` | Left-clicks, or double- or triple-clicks with COUNT 2 or 3. In many apps the first click on an inactive window only activates it, so run `activate` first. |
| `stagehand rightclick X,Y [COUNT]` | Right-clicks. |
| `stagehand key CODE [cmd shift option ctrl]` | Presses a virtual key code, with modifiers pressed and released as real keys: `stagehand key 36` is Return, `stagehand key 12 cmd` is Command-Q. |
| `stagehand type TEXT` | Types TEXT as Unicode characters. Quote it if it has spaces. |
| `stagehand windows [APP]` | Lists the windows of every regular app, or of one, as `App [index] x,y,w,h "title"`. |
| `stagehand place APP x,y,w,h [INDEX]` | Moves and resizes an app's window, by default its first. |
| `stagehand activate APP` | Brings an app to the front. |
| `stagehand open TARGET` | Opens a URL, file, bundle id or app name. Electron apps launch with flags that keep them painting while the session is switched out. |
| `stagehand run COMMAND...` | Runs a zsh command as the stage account in its GUI session and prints the output; a non-zero exit makes `stagehand` fail. |
| `stagehand install APP` | Copies an .app into the stage account's `~/Applications`, quits any running copy, and opens the new one the way `open` does. |
| `stagehand update` | Replaces the running agent with the copy `build.sh` published. |
| `stagehand password USER` | Stores the stage account's password in your login keychain, prompting for it. |
| `stagehand login` | Logs the stage account in over Screen Sharing and waits for its agent. |
| `stagehand logout` | Quits every stage app and logs the stage account out. |
| `stagehand wake` | Wakes the stage session's renderer now. |

Other Swift apps can drive the agent through the `StagehandShared` library product: `Stagehand.send(command, args)` returns the agent's `Response`, `Stagehand.stream()` yields the live view's JPEG frames, `Stagehand.login()` and `Stagehand.logout()` start and end the stage session, and `Stagehand.wakeIfNeeded()` wakes the renderer before a capture.

Don't use `run` to send Apple events to other apps (`osascript -e 'tell application ...'`). macOS shows the Automation prompt on the switched-out stage screen, where no one can answer it, and saves the unanswered prompt as a denial. The `windows`, `place` and `activate` commands use the agent's Accessibility grant instead.

## Security

`build.sh` creates `/Users/Shared/stagehand` owned by your account with mode 1777 (sticky and world-writable), so the stage account can create the socket there and no one else can delete or replace what the two accounts put in it. `install.sh` refuses to run in the folder owner's account and starts the agent with `--allow-uid` set to the folder owner's uid. The agent makes the socket mode 0666, reads the peer's uid from each connection with `getpeereid`, and closes any connection from another uid before reading it, logging the refusal.

Any process running as your account controls the stage account, because `run` executes any shell command there. The stage password stays in your login keychain, readable without a prompt only by `/usr/bin/security`, which the client runs to fetch it; it is sent only to Screen Sharing on 127.0.0.1, encrypted with the session's Diffie-Hellman key. Screenshots come back over the socket and are never written to the shared folder. `update` installs the published agent only if it meets the running agent's designated code requirement (same bundle id and signer).

The client doesn't check who is listening on the socket. On a Mac with other local accounts, one of them could bind `agent.sock` while the agent is not running and read the commands you send. Apps passed to `install` are copied into `/Users/Shared/stagehand/drop`, where every local account can read them until the agent has copied them and the client deletes them.
