# Security

## Reporting a vulnerability

Report vulnerabilities privately: on GitHub, open the repository's Security tab and choose **Report a vulnerability**. Don't open a public issue for a security problem.

Include your macOS version, the commit you built, and the steps that reproduce the problem.

## Supported versions

Fixes land on `main`. There are no releases, so build from the latest commit.

## Scope

Burner runs `account.sh` as root through `sudo`, makes stage accounts (admins with `--admin`), and runs an agent with Accessibility access and a shell in each stage account. These count as vulnerabilities:

- Another local account sends commands to a stage account's agent.
- Code running as you, or as a stage account, gets root without someone typing a password into `sudo`.
- A stage account writes to files outside its home folder and its folder in `/Users/Shared/burner`.
- A stage password leaves your login keychain for anything other than Screen Sharing on 127.0.0.1.

`run` executes any command as the stage account, and the agent can click and type anywhere in that account's session. Both are intended.

The security model is described in [ARCHITECTURE.md](ARCHITECTURE.md#security).
