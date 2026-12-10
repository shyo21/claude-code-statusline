# Claude Code status line on Windows: agent brief

You are installing a status line for Claude Code on this Windows machine for
the person you work with. The folder holds the program's source
(`statusline.cs`), its tests (`statusline.test.ps1`), a Claude Code theme
(`theme/dark-ansi-gray.json`) and `install.ps1`, which tests, compiles with
the C# compiler that ships with Windows, installs and checks it here;
nothing is downloaded. Your part is asking the person what the installer
cannot decide, running it, and handling what it stops on. It was built and
tested on Windows 11 Pro 26H2 with native Claude Code (not WSL). Tell the
person what you could not verify.

## What the person gets

Two lines under the prompt, refreshed every few seconds, the same as the
macOS bundle draws:

```
user@host in repo/sub/dir on <branch icon> main !?⇡1 +12 -3
Opus 5.5 high at █████    62% (124.2k) caching ↓120.0k ↑3.0k (29m) using █        12% (2h29m) ███▎     41% (2d23h4m)
```

- Line 1: user and host, the directory (repository name plus the path inside
  it, last three parts, with `/`), the git branch with its flags (`+` staged,
  `!` modified, `?` untracked, `✘` deleted, `⇡`/`⇣` ahead/behind), and lines
  added and removed in the working tree.
- Line 2: model and effort, context used (percent, then its tokens in
  parentheses), prompt cache read and write tokens with the time until the
  cache expires, then usage: the 5-hour window (only when the account
  reports one) and the 7-day window, each with the time to its reset.

Colors follow the terminal's ANSI palette, except the model (orange
`#F78C6C`) and usage (pink `#ff9cac`), which are fixed.

## Ground rules

- Ask before anything hard to undo: replacing an existing `statusLine`,
  changing the theme, deleting files. The installer stops on each of these
  until you pass the person's answer; never pass a `-Yes` they did not give.
- Do not install by hand or edit what the installer wrote. If it fails or
  stops on something you cannot resolve, tell the person and offer
  `FEEDBACK.md`.
- Talk to the person in their language. This brief is in English only because
  you are its reader.
- Run the installer with `-ExecutionPolicy Bypass` as shown: files that came
  through a browser carry the mark of the web, which the default policy
  refuses.
- If a step fails or needs adapting for this machine, offer `FEEDBACK.md`.

## Tell the person before installing

The usage part reads Claude Code's own login token from
`%USERPROFILE%\.claude\.credentials.json` (or `%CLAUDE_CONFIG_DIR%`) and calls
`GET https://api.anthropic.com/api/oauth/usage`, the endpoint Claude Code's
`/usage` screen uses. This endpoint is not a documented API. It is called only
when no session has brought a fresher value for five minutes or a reset time
has passed, at most once every five minutes across all sessions, and it backs
off after a failure. The call goes through the `curl.exe` built into
Windows, with the token on stdin, never in its arguments. Ask whether to go
on. If the person does not want this, stop here: there is no switch to turn
it off.

## Requirements

| What | Why | Check |
|---|---|---|
| .NET Framework 4.x, built into Windows 10 and 11 | its `csc.exe` compiles the program | `Test-Path "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"` |
| `git.exe` on PATH (Git for Windows) | the git part of line 1 (without it that part is left out), and the installer's tests and check, which need git 2.28 or later | `git --version` |
| Native Claude Code | the session JSON the program reads; a field an older version does not send (effort, cache expiry, usage) is left out of the line | `claude --version` |
| A Nerd Font in the terminal | the branch glyph (U+F418) | `[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); [char]0xF418` in the person's terminal shows a branch icon, not a box |

Nothing else is installed. Claude Code runs the status line command through
Git Bash when Git for Windows is installed and through PowerShell when it is
not; the command in step 3 works under both.

## Install

1. **Ask first.** Tell the person what the previous section says about the
   usage part, and ask whether to go on; if not, install nothing. Then ask
   whether they want the theme. Claude Code draws the status line in its dim
   text color, and the connecting words (`in`, `on`, `at`, `caching`,
   `using`) are drawn in palette color 7. Under Claude Code's `dark-ansi`
   theme Claude Code adds faint (SGR 2) to that dim color, which fades these
   words to gray as well. The shipped theme `dark-ansi-gray` is `dark-ansi`
   with only the dim color (`inactive`) set to color 246 of the 256-color
   palette, which gets no faint, so the words show plain white. If the person
   uses another theme (Claude Code's `dark`, `light` and the rest), tell them
   it also switches the whole interface to the ANSI palette; if they use a
   custom theme, tell them it replaces it.
2. **Run it** in this folder, in Windows PowerShell or PowerShell 7:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Yes usage -Theme yes   # or -Theme no
   ```

   `-Yes` takes several keys separated by commas (`-Yes usage,statusline`).
   It checks for `csc.exe` and `git`, then, before changing anything, stops
   on whatever needs the person: a first install without `-Yes usage`, a
   first install without `-Theme`, a `statusLine` in
   `%USERPROFILE%\.claude\settings.json` that runs another command
   (`-Yes statusline`), and a `themes\dark-ansi-gray.json` that differs from
   this bundle's or is a link (`-Yes theme-file`). It also stops on an edited
   file of the update skill (`-Yes skill`) and on files in that skill's
   folder this bundle never shipped (`-Yes skill-folder`). Then it runs
   `statusline.test.ps1` (its own cache, credentials, git repository and a
   stand-in for `curl.exe`; the person's cache, credentials and network are
   not touched), compiles the program to
   `%USERPROFILE%\.claude\statusline\claude-statusline.exe`, copies
   `CHANGELOG.md` next to it, puts the update skill
   (`skill\claude-code-statusline-update\`) in
   `%USERPROFILE%\.claude\skills\`, sets this in `settings.json`:

   ```json
   "statusLine": {
     "type": "command",
     "command": "C:/Users/<name>/.claude/statusline/claude-statusline.exe",
     "padding": 0,
     "refreshInterval": 5
   }
   ```

   with the program's absolute path in forward slashes (Git Bash drops
   backslashes), or its short (8.3) form when the path has a space, which
   Git Bash would cut it at (`padding: 0` keeps the lines flush left;
   `refreshInterval: 5` redraws every five seconds, which keeps the cache
   expiry and reset times moving). It sets
   `"theme": "custom:dark-ansi-gray"` and copies the theme when asked, writes
   `settings.json` with two-space indents as Claude Code does, renders once
   in a throwaway git repository, and then keeps the bundle's `build.json`
   next to the program. That render is live: with no usage
   value cached yet, it also starts the first usage call in the background.
3. **Read what it prints.** One line per step:

   | Line | Means |
   |---|---|
   | `ok:` | already as it should be |
   | `changed:` | installed or set now |
   | `CHANGES:` | on an update, the `CHANGELOG.md` entries newer than the installed copy: read them and tell the person what changed |
   | `STOP:` and `NEXT:` | exit code 2: nothing was changed; `NEXT` says what to ask the person and which option to run again with |
   | `FAILED:` | exit code 1: a step failed, with why; tell the person, and offer `FEEDBACK.md` |
   | `note:` | an old copy of the program a session still held stays until the next run |
   | `backups of everything changed:` | the dated folder in the profile folder holding what it replaced |
   | `DONE` | finished |
   | `PERSON:` | something only the person can do or see: pass it on |

4. **Check with the person.** Ask them to look at the status line in Claude
   Code, the branch icon included (a box means the terminal font is not a
   Nerd Font). A running session picks up the changed `statusLine` setting by
   itself, so nothing needs a restart. The usage part appears after the next
   response.

Report what it installed and how it checked it.

## Updating an earlier install

Run the installer in this folder with no options. It recognizes the install
(from the installer or from an earlier bundle's steps), asks nothing it asked
before, prints the newer `CHANGELOG.md` entries (`CHANGES:`; an install
without that copy came from the 2026-12-06 bundle), and replaces the
program: a session drawing with the old one at that moment keeps it until it
ends, and the next run clears it. Tell the person what the entries say and
report what it replaced.

The installer also puts the `claude-code-statusline-update` skill in
`%USERPROFILE%\.claude\skills\claude-code-statusline-update\`: asked to
update the status line, an agent downloads the latest release, checks it
against what is installed, and follows this section from the new folder only
when the release differs. Tell the person that from now on asking an agent
to update the status line is enough.

## Where things are

| Path | Holds |
|---|---|
| `%USERPROFILE%\.claude\statusline\claude-statusline.exe` | the program |
| `%USERPROFILE%\.claude\statusline\CHANGELOG.md` | the installed bundle's changelog |
| `%USERPROFILE%\.claude\statusline\source.sha256` | the hash of the source the program was compiled from; a rerun with the same source skips the compile |
| `%USERPROFILE%\.claude\statusline\build.json` | the installed bundle's build id, which the update skill compares with the latest release's |
| `%USERPROFILE%\.claude\skills\claude-code-statusline-update\` | the update skill: `SKILL.md` and `fetch.ps1` (under `CLAUDE_CONFIG_DIR` when that is set) |
| `%USERPROFILE%\.claude\statusline\skill.json` | the hashes of the skill files the installer last wrote; a copy matching neither them nor the bundle's was edited, and the installer stops on it |
| `%USERPROFILE%\claude-statusline-backup-<date>\` | what the installer replaced that day, at its place under the profile folder; the first copy of the day stays |
| `%LOCALAPPDATA%\claude-statusline\` (or `%XDG_CACHE_HOME%\claude-statusline\`) | `usage-7d.tsv` and `usage-5h.tsv` (percent, reset, observed at), `poll.state`, `last-error` (why the last usage call failed), `merge-error`, and `git\` (per-session git results reused by idle sessions for up to five minutes; one file per session transcript, so a render without a transcript, like the check, makes none) |

## Uninstall

Remove the `statusLine` block (and the `theme` line, if the installer set it) from
`settings.json`, then delete `%USERPROFILE%\.claude\statusline\`,
`%USERPROFILE%\.claude\skills\claude-code-statusline-update\`,
`%USERPROFILE%\.claude\themes\dark-ansi-gray.json` and
`%LOCALAPPDATA%\claude-statusline\`. Ask first.
