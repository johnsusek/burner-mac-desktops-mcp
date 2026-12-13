<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo-light.svg" width="128" height="128" alt="">
  </picture>
<h1 align="center">stagehand</h1> 
</p>


stagehand drives the GUI sessions of other macOS accounts from your own. Each "stage" account has its own GUI session next to yours, started by `stagehand login` with no fast user switching, and the `stagehand` command takes screenshots, sends pointer and key events, places windows and runs shell commands on that account's screen. Your own screen, pointer and focused app are never touched, so UI checks and screenshot runs can happen while you keep working. `stagehand create` makes a new stage account in one step, so each job can have a clean one.

A small agent app runs in each stage account's session and answers `stagehand` over a Unix socket in `/Users/Shared/stagehand/USER`. Events go in at the session event tap, which reaches the stage session even when it is switched out, and the agent never warps the pointer of whoever is at the console. Screenshots come over Screen Sharing from your own account.

## Requirements

- macOS 15 or later, and a Swift 6 toolchain (Xcode 16 or later).
- An admin account to run stagehand from, since making and deleting stage accounts needs sudo.
- A Developer ID Application signing identity in your keychain. The agent's Accessibility grant is tied to its signature, so each build has to be signed by the same identity for the grant to survive an update. `build.sh` uses the first Developer ID Application identity it finds; set `STAGEHAND_IDENTITY` to pick another.
- Screen Sharing turned on in System Settings > General > Sharing.

## Install

1. Run `./build.sh`. It builds and signs both programs, installs the client to `~/.local/bin/stagehand`, and publishes the agent and `account.sh` to `/Users/Shared/stagehand`.
2. Run `stagehand create stage1`, or any other short account name. A Terminal window opens where sudo asks for your password, and then the new account logs in.
3. Check it with `stagehand display`.

To use an account you already have, store its password with `stagehand password USER` and run `stagehand setup USER`.

After you change stagehand, run `./build.sh` again. Agents in logged-in stage accounts replace themselves with the new build. A logged-out account gets it from `stagehand --user USER update` after its next login. `setup` only needs another run if the LaunchAgent changes.

## Stage accounts

`create` makes an admin account with a random 24-character password and stores the password in your login keychain, so no one ever types it. It also skips Setup Assistant at the account's first login, installs the agent and a LaunchAgent that starts it at every login, and logs the account in. Stage accounts have the screen saver off, because a session that locks has no one to unlock it, and a new account gets Do Not Disturb turned on after its first login. The agent needs Accessibility to post events and move windows. macOS stores that grant once per Mac, not per account, matched to the agent's signature, so you allow StagehandAgent under System Settings > Privacy & Security > Accessibility once, in any account. Do that if `display` shows `accessibility (post events): false`.

Keyboards, mice and trackpads are shared by every session, and each session writes its own account's input settings (modifier keys, key repeat, tracking and scrolling) to them when it logs in or a device reconnects. A stage account with default settings would undo yours, so it holds a copy of them. `setup` and `create` write the copy before the account's first login, and every `stagehand` command refreshes it in a logged-in stage account after you change yours. `login` refuses a logged-out account whose copy is out of date, until `stagehand setup USER` gives it a new one.

`delete` logs a stage account out, then deletes it with its home folder and forgets its password. It refuses accounts that `setup` didn't prepare.

`--user USER` before the command picks the stage account; while there is only one, it can be left out. `stagehand users` lists them.

## Login and logout

`stagehand login` connects to the local Screen Sharing server as the stage account. When that account is logged out, Screen Sharing logs it in and the new session runs beside yours like a fast-user-switching one. The command returns once the agent in that session answers. `stagehand logout` quits every app in the stage session, force-quits any still open after 10 seconds (unsaved work in them is lost), then logs the account out, even from a locked screen. Each login dismisses the System Settings notices (background items, added extensions) that macOS shows at login, since Do Not Disturb doesn't hold them back. `stagehand dismiss` does the same at any time. The agent logs to `~/Library/Logs/stagehand-agent.log` in the stage account.

## Captures

`shot` and `stream` attach a Screen Sharing viewer to the stage session from your account and read its framebuffer, so the agent needs no Screen Recording grant. An attached viewer also makes a switched-out session draw Metal content (web pages, WebKit views, GPU-drawn terminals), which comes out blank otherwise. Displays at different scales are refused, because the framebuffer covers every display at one scale. While your own screen is locked, the stage session shows the lock screen too.

## Commands

Coordinates are global points with the origin at the top left of the main display. A point off every display is refused, because the window server would move it to the nearest screen edge and click there. App names are a running app's name or its bundle id.

| Command | Does |
| --- | --- |
| `stagehand users` | Lists stage accounts and whether each is logged in. |
| `stagehand create USER` | Makes a stage account, sets it up and logs it in; sudo asks for your password in Terminal. |
| `stagehand setup USER` | Installs the agent in an existing account whose password `password` stored; sudo asks in Terminal. |
| `stagehand delete USER` | Logs a stage account out and deletes it with its home folder; sudo asks in Terminal. |
| `stagehand password USER` | Stores an existing account's password in your login keychain, prompting for it. |
| `stagehand display` | Prints the stage user, whether the agent holds Accessibility, and each display's origin, size in points and scale. |
| `stagehand shot [x,y,w,h] [--1x] [--out FILE]` | Captures the stage screen, or a region in points, as a PNG at the display's scale (one pixel per point with `--1x`); writes it to FILE or a temp file and prints the path. On stderr it prints the point each pixel maps to, such as `pixel px,py is point 100 + px/2, 40 + py/2`. A region has to fit on one display. |
| `stagehand stream [--count N] [--out DIR]` | Saves N frames (default 4) of the live view, JPEGs at one pixel per point and about 4 a second, to DIR or a temp folder and prints each path. |
| `stagehand dismiss` | Swipes away the notification banners at the top right of the main display and prints how many went. |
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
| `stagehand login` | Logs the stage account in over Screen Sharing and waits for its agent. |
| `stagehand logout` | Quits every stage app and logs the stage account out. |

Other Swift apps can drive stage accounts through the `StagehandShared` library product, where every call names its account: `Stagehand.send(command, args, user:)` returns the agent's `Response`, `Stagehand.shot(user:region:onePixelPerPoint:)` returns a PNG, `Stagehand.stream(user:)` yields the live view's JPEG frames, `Stagehand.login(user:)` and `Stagehand.logout(user:)` start and end a session, and `Stagehand.create(user:)`, `setup(user:)`, `delete(user:)` and `users()` manage the accounts.

Don't use `run` to send Apple events to other apps (`osascript -e 'tell application ...'`). macOS shows the Automation prompt on the switched-out stage screen, where no one can answer it, and saves the unanswered prompt as a denial. The `windows`, `place` and `activate` commands use the agent's Accessibility grant instead.

## Security

`build.sh` creates `/Users/Shared/stagehand` owned by your account with mode 755. `account.sh setup`, run as root, gives each stage account a folder there that only that account can write, so no other account can put a socket where its agent's should be. It starts the agent with `--allow-uid` set to the uid that ran sudo. The agent makes the socket mode 0666, reads the peer's uid from each connection with `getpeereid`, and closes any connection from another uid before reading it, logging the refusal.

Any process running as your account controls every stage account, because `run` executes any shell command there, and stage accounts are admins. Stage passwords stay in your login keychain, readable without a prompt only by `/usr/bin/security`, which the client runs to fetch them. They go to `security` and `dscl` on stdin, never in a command line, and over the network only to Screen Sharing on 127.0.0.1, encrypted with the session's Diffie-Hellman key. Screenshots stay in your account and are never written to the shared folder. `update` installs the published agent only if it meets the running agent's designated code requirement (same bundle id and signer).

`account.sh` runs as root from the shared folder, which your account can write, so any process running as your account can change what it does the next time you type your sudo password for it. Apps passed to `install` are copied into `/Users/Shared/stagehand/drop`, where every local account can read them until the agent has copied them and the client deletes them.
