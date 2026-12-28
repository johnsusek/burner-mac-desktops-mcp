# Security

## Reporting a vulnerability

Report vulnerabilities privately: on GitHub, open the repository's Security tab and choose **Report a vulnerability**. Don't open a public issue for a security problem.

Include your macOS version, the output of `burner version` (and the commit, if you built from source), and the steps that reproduce the problem.

## Supported versions

Fixes go into a new release, and only the latest release is supported. Update with `brew upgrade`.

## Scope

Burner runs `account.sh` as root through `sudo`, makes burner accounts (admins with `--admin`), and runs an agent with Accessibility access and a shell in each burner account. These count as vulnerabilities:

- Another local account sends commands to a burner account's agent.
- Code running as you, or as a burner account, gets root without someone typing a password into `sudo`.
- A burner account reads files inside your home folder.
- A burner account writes to files outside its home folder and its folder in `/Users/Shared/burner`.
- A burner password leaves your login keychain for anything other than Screen Sharing on 127.0.0.1.

`run` executes any command as the burner account, and the agent can click and type anywhere in that account's session. Both are intended.

The security model is described in [ARCHITECTURE.md](ARCHITECTURE.md#security).
