<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo-light.svg" width="128" height="128" alt="">
  </picture>
<h1 align="center">Burner</h1>
</p>
<p align="center">Background macOS desktops for agents and UI tests, <b>without a virtual machine</b></p>
<p align="center"><a href="https://glama.ai/mcp/servers/johnsusek/burner-mac-desktops-mcp"><img src="https://glama.ai/mcp/servers/johnsusek/burner-mac-desktops-mcp/badges/score.svg" height="20" alt="Burner on Glama"></a></p>

Burner creates extra user accounts on your Mac and drives their desktops in the background. Take screenshots, click, type, open apps and run shell commands in a real logged-in session while your own screen and pointer are left alone. Use it from the command line, or as an MCP server.

A burner account shares the Mac's system and apps, so it needs no disk image and reserves no memory. Measured against a [Tart](https://tart.run) VM with 4 CPUs and 8 GB:

<img src="assets/compare.svg" width="591" alt="Memory: burner 2.7 GB, Tart VM 8.2 GB. Disk: burner 143 MB, Tart VM 26 GB. Connect: burner 0.01 s, Tart VM 15.5 s.">

You can also **create and run unlimited burner accounts** - rather than only two like the macOS VM limit.

## Features

- Sessions run in the background. Login goes over the local Screen Sharing server, so nothing switches users on your screen.
- Uses accessibility APIs to capture screen, post input, manage apps & windows - faster than reading screenshots and sending coordinates to click.
- `create` makes an account ready for unattended use: Setup Assistant skipped, Do Not Disturb on, the screen saver off, a bare Dock and a black wallpaper.
- Each session claims the account it uses, so two agents never share a desktop.

## Requirements

- macOS 15 or later
- Screen Sharing turned on in System Settings > General > Sharing
- An admin account that can `sudo`, and a terminal to run `create`, `setup` and `delete` in
- Every display at the same scale

## Install

```sh
brew install --cask johnsusek/tap/burner
```

The first `burner create` stops until you turn on BurnerAgent in System Settings > Privacy & Security > Accessibility (add `/Users/Shared/burner/owner-files/BurnerAgent.app` if it isn't listed). Then run `create` again. One approval covers every burner account.

After `brew upgrade`, each account gets the new agent the next time you use it.

## Burner accounts

```sh
burner create bench     # make an account, set it up, log it in
burner delete bench     # log out, then remove the account, its home folder and its password
```

`create` stores a generated password in your login keychain, and all three commands ask for your `sudo` password in the terminal. If macOS asks to let your terminal administer the computer, click Allow; the command waits until you do. `create --admin` makes an admin account, for apps that install helpers or packages. `setup` and `delete` refuse accounts that `create` didn't make.

A burner account takes the display layout your screens have when it logs in, and keeps it when you change your screens later. To give burner accounts a different resolution, set your own displays to it before `create`, and switch back once the account is logged in.

## Commands

```
burner <command> [USER] [args]
```

`USER` can be left out while only one burner account exists, so `burner logout bench` and `burner logout` do the same thing if `bench` is your only one. `burner help` lists every command.

| Group | Commands |
| --- | --- |
| Accounts | `users`, `create`, `setup`, `delete` |
| Session | `login`, `logout`, `display`, `update`, `tunnel`, `vnc` |
| Capture | `shot`, `stream`, `dismiss` |
| Input | `move`, `glide`, `drag`, `click`, `rightclick`, `scroll`, `pointer`, `key`, `type` |
| Apps and windows | `open`, `activate`, `close`, `windows`, `elements`, `press`, `place`, `install`, `run` |

Coordinates on the command line are global points, not screenshot pixels, and `shot` prints how its pixels map to points. The [command reference](ARCHITECTURE.md#command-reference) has each command's arguments, limits and timeouts.

## MCP server

`burner mcp` serves the same commands as MCP tools over stdio. To add it to Claude Code for every project:

```sh
claude mcp add -s user burner -- "$(which burner)" mcp
```

- Each tool takes an optional `user`. Without one, the tool uses the account its session already holds, or else a free one.
- A session claims the account it uses. Other sessions are refused until it exits, makes no call for 15 minutes, or calls `release`.
- `create`, `setup` and `delete` return the command for you to run in a terminal, because `sudo` asks for your password there.

## Build from source

```sh
./build.sh
```

`build.sh` needs a Swift 6 toolchain, Xcode 26 or later and a Developer ID Application identity in your keychain, or another one named in `BURNER_IDENTITY`. It links the client at `~/.local/bin/burner`, so `~/.local/bin` has to be on your `PATH`.

## Documentation

[ARCHITECTURE.md](ARCHITECTURE.md) has the command reference, MCP tools, Swift library, security model, file paths and troubleshooting.

## License

MIT. See [LICENSE](LICENSE). To report a vulnerability, see [SECURITY.md](SECURITY.md).
