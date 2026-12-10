**English** | [한국어](README.ko.md)

# claude-code-statusline

An agent-ready two-line status line for [Claude Code](https://code.claude.com) on macOS and Windows.

Download the zip for your OS from [Releases](https://github.com/shyo21/claude-code-statusline/releases/latest), unzip it, and hand the folder to your coding agent. Everything inside is written for the agent: it runs the bundle's installer, which tests and compiles the program on your machine, installs it and checks it, and the agent confirms the result with you.

```
user@host in repo/sub/dir on  main !?⇡1 +12 -3
Opus 5.5 high at █████    62% (124.2k) caching ↓120.0k ↑3.0k (29m) using █        12% (2h29m) ███▎     41% (2d23h4m)
```

## Quick Start

1. Download the bundle for your OS from the [latest release](https://github.com/shyo21/claude-code-statusline/releases/latest):
   - macOS: `claude-code-statusline-macos.zip`
   - Windows: `claude-code-statusline-windows.zip`
2. Unzip it anywhere.
3. Tell your agent:
   - First install: *"Follow `HANDOFF.md` in this folder to install the status line."*
   - Updating: *"Follow the 'Updating an earlier install' section of `HANDOFF.md` in this folder."*

Before installing, the agent tells you how the usage part works (it reads Claude Code's login token and calls the endpoint behind `/usage`) and asks whether to go ahead. It also asks whether you want the bundled Claude Code theme. The installer (`install.sh` on macOS, `install.ps1` on Windows) does the rest and stops before replacing anything someone else set, so the agent can ask you.

Once installed from a bundle newer than 2026-12-09, later updates need no download: ask your agent *"Update the status line."* Its `claude-code-statusline-update` skill checks the latest release and installs it only when it differs from yours.

## What It Shows

| Line | Contents |
|---|---|
| 1 | user@host, the directory (repository name plus the path inside it), git branch with staged `+` / modified `!` / untracked `?` / deleted `✘` flags, ahead/behind, and lines added and removed |
| 2 | model and effort, context used (percent and tokens), prompt cache read/write tokens and time until the cache expires, and usage: the 5-hour window (when your account has one) and the 7-day window, each with time to reset |

Usage values come from what Claude Code passes to the status line, shared across sessions through a small cache, so one active session keeps every session current. When no session has brought a fresher value for five minutes or a reset time has passed, the program asks `GET /api/oauth/usage` (the endpoint Claude Code's `/usage` screen uses; not a documented API) with Claude Code's own login token, at most once every five minutes and backing off on failure.

## How It Is Built

The two OSes draw the same lines with native code and need nothing beyond what the OS or `git` already brings:

| | macOS | Windows |
|---|---|---|
| Program | Swift, compiled at install with the Command Line Tools' `swiftc` | C#, compiled at install with the `csc.exe` of the .NET Framework built into Windows |
| Idle session, one render | about 4 ms | about 45 ms (.NET start alone is about 33 ms) |
| Git work | none for an idle session (cached up to five minutes); the repository root is found without starting git | same |
| Login token | macOS Keychain, through `security` | `%USERPROFILE%\.claude\.credentials.json` |

Measured on an Apple Silicon Mac and a Windows 11 desktop (medians).

## Requirements

- Claude Code (native on Windows, not WSL).
- macOS: the Command Line Tools (`xcode-select --install`; a Mac where `git` works has them).
- Windows: Windows 10 or 11 (.NET Framework 4.x is built in; checked on Windows 11); Git for Windows for the git part and the tests.
- A [Nerd Font](https://www.nerdfonts.com) in your terminal for the branch icon.

## Feedback & Contributing

Both bundles include `FEEDBACK.md`. Share feedback or bug reports on [GitHub Issues](https://github.com/shyo21/claude-code-statusline/issues), optionally with a linked PR for general-purpose fixes. Your agent can prepare the post, scrubbing personal values and asking your permission before posting.

## Repository Layout

| Path | Description |
|---|---|
| `bundles/shared/` | `FEEDBACK.md`, the optional Claude Code theme `dark-ansi-gray`, and the update skill `claude-code-statusline-update` |
| `bundles/macos/` | `statusline.swift`, its tests, the installer (`install.sh`, `install.py`), the update skill's `fetch.py` and its tests, and the agent's install brief |
| `bundles/windows/` | `statusline.cs`, its tests, the installer (`install.ps1`), the update skill's `fetch.ps1` and its tests, and the agent's install brief |
| `build.py` | builds both zips into `dist/<date>/` (published via GitHub Releases), each with the build hash the update skill compares with the installed one |

## License

[MIT](LICENSE)
