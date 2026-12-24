<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo-light.svg" width="128" height="128" alt="">
  </picture>
<h1 align="center">Burner</h1>
</p>
<p align="center"><b>Create macOS user accounts and control their real logged-in desktop sessions</b></p>

Drive other macOS user accounts on your system: take screenshots, stream frames, click, type, open apps and run shell commands in their GUI sessions. Use it from the command line, or as an MCP server from Claude Code and other MCP clients.

Burner sessions run in the background. Login goes over the local Screen Sharing server, so there is no fast user switching.

```sh
burner create bench            # make an account, set it up, log it in
burner open Safari
burner windows Safari          # find the window's frame in points
burner click 600,400
burner type "hello"
burner shot --1x               # prints the PNG's path

claude mcp add -s user burner -- ~/.local/bin/burner mcp   # the same commands as MCP tools
```

## Contents

- [Requirements](#requirements)
- [Build and install](#build-and-install)
- [MCP server](#mcp-server)
- [Burner accounts](#burner-accounts)
- [Compared with a Tart VM](#compared-with-a-tart-vm)
- [Command reference](#command-reference)
- [Coordinates and captures](#coordinates-and-captures)
- [License](#license)

## Requirements

| Requirement | Why |
| --- | --- |
| macOS 15 or later | `platforms: [.macOS(.v15)]` in `Package.swift`, `LSMinimumSystemVersion` 15.0 for the agent |
| Swift 6 toolchain | `swift-tools-version: 6.0` (sources compile in Swift 5 language mode) |
| A Developer ID Application signing identity in your keychain | `build.sh` signs the agent and client with hardened runtime; override with `BURNER_IDENTITY` |
| Screen Sharing turned on (System Settings > General > Sharing) | Login, screenshots and streams all go through `127.0.0.1:5900` |
| An admin account you can `sudo` from | Creating, setting up and deleting burner accounts runs `account.sh` as root |
| A terminal for `create`, `setup` and `delete` | `sudo` reads your password from it |
| `~/.local/bin` on your `PATH` | Where `build.sh` installs the `burner` client |
| All burner displays at the same scale | Captures refuse mixed-scale display layouts |

## Build and install

```sh
./build.sh
```

`build.sh` signs both programs, installs the client to `~/.local/bin/burner`, installs `account.sh` to `/usr/local/libexec/burner` (asking for your `sudo` password when the script changed), publishes the agent to `/Users/Shared/burner/owner-files`, and updates the agent in every logged-in burner account. A logged-out account gets the new agent from `burner --user USER update` after its next login.

| Environment variable | Effect |
| --- | --- |
| `BURNER_IDENTITY` | Code signing identity to use instead of the keychain's first Developer ID Application identity |

## MCP server

`burner mcp` runs an MCP server over stdio with one tool per command. To add it to Claude Code for every project:

```sh
claude mcp add -s user burner -- ~/.local/bin/burner mcp
```

- Each tool takes an optional `user`. Left out, it means the account the session already uses, or else a free one.
- A session's tools claim the account they use, and other sessions' tools refuse it until the claim lapses: when the session exits or makes no call for 15 minutes. `release` frees it sooner, and `claim` with `take` takes over a claim from a session that has stopped. The CLI ignores claims.
- `shot` and `stream` return images inline, scaled so the long edge is at most 1920 pixels. Set `native` on `shot` to capture at the display's own scale, or `display` to capture a display other than the main one.
- Pointer tools (`click`, `move`, `drag`, `scroll`...) take pixel positions in the last image `shot` or `stream` returned, so a client never converts to points. A `shot` region, in the same pixels, zooms in on part of the last image. `windows`, `place` and `display` stay in points.
- `batch` runs a list of tools in order, with `wait` steps between them, and stops at the first that fails.
- `create`, `setup` and `delete` only return the `burner` command for you to run in a terminal, since it asks for your password.
- A failed command returns a tool error with the message the CLI would print.

## Burner accounts

```sh
burner create bench
```

`create` generates a password, stores it in your login keychain, and asks for your `sudo` password in the terminal. It then makes a standard account (an admin one with `--admin`), installs the agent as a LaunchAgent, skips Setup Assistant, turns the screen saver off, copies your input settings, empties the Dock down to Finder and Trash, hides desktop widgets, logs the account in, turns Do Not Disturb on and sets a black wallpaper.

A burner account gets the display layout your screens have when it logs in, and holds on to it when you change your screens later. To give burners a different resolution, set your own displays to it before you create them, and switch back once they're logged in.

`setup` reinstalls the agent and copies your input settings again:

```sh
burner setup bench
```

`delete` logs the account out and removes it, its home folder and its keychain item. `setup` and `delete` refuse accounts that `create` didn't make.

```sh
burner delete bench
```

## Compared with a Tart VM

The numbers below come from a 12-core, 32 GB Mac on macOS 27.2, comparing a `bench` burner account with a [Tart](https://tart.run) clone of a macOS 26 image set to 4 CPUs and 8 GB.

| | Burner account | Tart VM |
| --- | --- | --- |
| Memory | About 2 to 3 GB, used by the session's own processes | 8.2 GB, held by the VM from boot whatever the guest uses |
| CPU | Shares the Mac's cores | 4 virtual CPUs |
| Disk | 143 MB home folder, with the system and apps shared | 26 GB base image; a clone starts near zero and grew 425 MB in its first 90 s |
| Start | `login` takes 19 s, including the wait for notices | Clone in under 1 s, network up 10 s after launch |
| Running at once | As many as memory allows | Two, macOS's limit for macOS guests |
| macOS version | The Mac's own | Any image |
| Isolation | Shares the system, apps, input devices and display settings with you | Its own system and disk |

## Command reference

```
burner [--user USER] <command> [args]
```

- `--user USER` must be the first argument.
- `--user` can be left out while exactly one burner account exists.
- `-h`, `--help` or `help` print usage and exit with status 2.
- Errors print `burner: <message>` on stderr and exit with status 1.

### Account commands

These run in your account and work while the burner account is logged out. Each names its account directly and ignores `--user`.

| Command | Behavior |
| --- | --- |
| `users [--status]` | Lists GUI session, agent status and MCP claim for each burner account. Use `--status` for tab-separated output. |
| `create USER [--admin]` | Makes, sets up and logs in a new burner account (sudo in the terminal). Refuses until BurnerAgent has Accessibility. `--admin` makes an admin account, for apps that install helpers or packages |
| `setup USER` | Reinstalls the agent and input settings in a burner account, then logs it in (sudo in the terminal) |
| `delete USER` | Logs out and deletes a burner account and its home folder (sudo in the terminal) |

`USER` must match `[a-z_][a-z0-9_]{0,30}` and cannot be the account running burner.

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
| `key CODE [cmd] [shift] [option] [ctrl]` | Presses a virtual key code (decimal, e.g. `36` for Return), with modifiers pressed and released as real keys |
| `type TEXT` | Types text as Unicode key events; newlines go as Return (key 36) and tabs as Tab (key 48) |

### App and window commands

| Command | Behavior |
| --- | --- |
| `open TARGET` | Opens a URL, a file path (`~` expanded), a bundle id or an app name, tried in that order. A file in your home folder, which burner accounts can't read, opens as a copy in the burner account's temporary folder |
| `activate APP` | Brings a running app (by name or bundle id) to the front |
| `close` | Closes every app's windows, menu-bar apps' too, leaving the apps running |
| `windows [APP]` | Lists windows of every regular app, or of one app, as `App [index] x,y,w,h "title"` |
| `place APP x,y,w,h [INDEX]` | Moves and resizes an app's window (default index 0) |
| `install APP` | Copies a local `.app` into the burner account's `~/Applications`, quitting running copies first, and launches it |
| `run COMMAND...` | Runs the arguments, joined by spaces, with `/bin/zsh -c` in the burner GUI session. Prints combined stdout and stderr. A non-zero exit prints `exit N` and the output, and the client exits 1 |

`open` resolves app names by bundle id, then by a running app's name, then by looking for `NAME.app` in `/Applications`, `/Applications/Utilities`, `/System/Applications`, `/System/Applications/Utilities` and `~/Applications`.

### Behaviors worth knowing

- **Electron apps.** `open` and `install` detect `Electron Framework.framework` and launch with `--disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-features=CalculateNativeWinOcclusion`, because Chromium stops painting windows it believes are hidden. If the app was already running, the output says to quit and reopen it to get the flags.
- **`run` timeout.** Commands are killed, with their whole process group, after 60 seconds. Start long-running work with `nohup COMMAND > LOG 2>&1 &`. Output goes to a temp file instead of a pipe, so background children don't block the agent.
- **One command at a time.** A slow `run` delays every other command.
- **Client timeout.** The client waits up to 90 seconds for an answer.
- **Login guard.** `login` refuses if your input settings changed since the burner account's last copy, because its login would write the old ones back to the shared devices. Run `burner setup USER` first.
- **Display settings.** A burner login makes that account the Mac's console user, and macOS then loads its Night Shift, True Tone and auto-brightness settings onto your display. `login` and `create` read yours first and put them back.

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



## License

MIT. See [LICENSE](LICENSE). To report a vulnerability, see [SECURITY.md](SECURITY.md).

---
Internals, the Swift library, the security model, file paths and troubleshooting are in [ARCHITECTURE.md](ARCHITECTURE.md).