# Claude Code status line on Windows: agent brief

You are installing a status line for Claude Code on this Windows machine for
the person you work with. The folder holds the program's source
(`statusline.cs`), its tests (`statusline.test.ps1`), and a Claude Code theme
(`theme/dark-ansi-gray.json`). You compile the program here with the C#
compiler that ships with Windows; nothing is downloaded. It was built and
tested on Windows 11 Pro 26H2 with native Claude Code (not WSL). Check each
step on this machine anyway, and tell the person what you could not verify.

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
  changing the theme, deleting files. Look at a target before deleting it.
- Merge into `%USERPROFILE%\.claude\settings.json`; never overwrite it. Keep a
  copy of it before the first edit.
- Talk to the person in their language. This brief is in English only because
  you are its reader.
- Files that came through a browser carry the mark of the web. If PowerShell
  refuses to run `statusline.test.ps1` for it, tell the person and run
  `Unblock-File` on the folder's files.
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
| `git.exe` on PATH (Git for Windows) | the git part of line 1 (without it that part is left out), and the tests of step 1, which need git 2.28 or later | `git --version` |
| Native Claude Code | the session JSON the program reads; a field an older version does not send (effort, cache expiry, usage) is left out of the line | `claude --version` |
| A Nerd Font in the terminal | the branch glyph (U+F418) | `[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); [char]0xF418` in the person's terminal shows a branch icon, not a box |

Nothing else is installed. Claude Code runs the status line command through
Git Bash when Git for Windows is installed and through PowerShell when it is
not; the command in step 3 works under both.

## Install

1. **Test.** In this folder:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File statusline.test.ps1
   ```

   It compiles the program into a temporary folder and runs it against its
   own cache, credentials, git repository and a stand-in for `curl.exe`; the
   person's cache, credentials and network are not touched. It ends with
   `N passed, 0 failed`.
2. **Compile.**

   ```powershell
   New-Item -ItemType Directory -Force "$HOME\.claude\statusline" | Out-Null
   & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /optimize `
     "/out:$HOME\.claude\statusline\claude-statusline.exe" .\statusline.cs
   Copy-Item .\CHANGELOG.md "$HOME\.claude\statusline\"
   ```

   The copy of `CHANGELOG.md` tells a later update which bundle is installed.

3. **Settings.** If `%USERPROFILE%\.claude\settings.json` already has a
   `statusLine`, show it to the person and ask before replacing it; keep the
   old block in the backup. Then set the command to the program's absolute
   path written with forward slashes (Git Bash drops backslashes), for
   example from `("$HOME\.claude\statusline\claude-statusline.exe" -replace '\\','/')`:

   ```json
   "statusLine": {
     "type": "command",
     "command": "C:/Users/<name>/.claude/statusline/claude-statusline.exe",
     "padding": 0,
     "refreshInterval": 5
   }
   ```

   If that path has a space (a profile folder such as `C:\Users\Jane Doe`),
   Git Bash cuts the command there and nothing is drawn. Use the path's short
   (8.3) form instead, which has no space and runs under Git Bash and
   PowerShell alike:

   ```powershell
   (New-Object -ComObject Scripting.FileSystemObject).GetFile("$HOME\.claude\statusline\claude-statusline.exe").ShortPath -replace '\\','/'
   ```

   If the short form still has a space, that drive keeps no short names: stop
   and tell the person.

   `padding: 0` keeps the lines flush left; `refreshInterval: 5` redraws every
   five seconds, which keeps the cache expiry and reset times moving.
4. **Theme (ask).** Claude Code draws the status line in its dim text color,
   and the connecting words (`in`, `on`, `at`, `caching`, `using`) are drawn
   in palette color 7. Under Claude Code's `dark-ansi` theme
   Claude Code adds faint (SGR 2) to that dim color, which fades these words
   to gray as well. The shipped theme `dark-ansi-gray` only sets the dim color
   (`inactive`) to color 246 of the 256-color palette, which gets no faint, so
   the words show plain white. The theme is `dark-ansi` with that one change:
   if the person uses another theme (Claude Code's `dark`, `light` and the
   rest), tell them it also switches the whole interface to the ANSI palette.
   Ask the person whether they want it. If yes:

   ```powershell
   New-Item -ItemType Directory -Force "$HOME\.claude\themes" | Out-Null
   Copy-Item theme\dark-ansi-gray.json "$HOME\.claude\themes\"
   ```

   and set `"theme": "custom:dark-ansi-gray"` in `settings.json`. If they already use a custom theme, tell them what it
   would replace.
5. **Check.** Render once by hand from inside a git repository: one of the
   person's projects, or a throwaway folder after `git init` (the unzipped
   bundle is not one):

   ```powershell
   [Console]::InputEncoding = [Console]::OutputEncoding = $OutputEncoding = [Text.UTF8Encoding]::new($false)
   '{"cwd":"' + ($PWD.Path -replace '\\','\\') + '","model":{"display_name":"Test"}}' |
     & "$HOME\.claude\statusline\claude-statusline.exe"
   ```

   Two lines, the first naming this directory and its branch. Then ask the
   person to look at the status line in Claude Code, the branch icon
   included. A running session picks up the changed `statusLine` setting by
   itself, so nothing needs a restart. The usage part appears after the
   next response.

   This render is live: with no usage value cached yet, it also starts the
   first usage call in the background (the credentials read and request
   that "Tell the person before installing" describes).

Report what you installed and how you checked it.

## Updating an earlier install

Read the entries of `CHANGELOG.md` newer than the installed copy,
`%USERPROFILE%\.claude\statusline\CHANGELOG.md`, and tell the person what
changed. An install without that copy came from the 2026-12-06 bundle, the
only earlier one. Then run step 1 and step 2 (compile, then copy
`CHANGELOG.md`). If Windows refuses to replace the program because a session is drawing with it at that
moment, run the compile again. Apply any settings change the entries name.
Report what you replaced.

## Where things are

| Path | Holds |
|---|---|
| `%USERPROFILE%\.claude\statusline\claude-statusline.exe` | the program |
| `%USERPROFILE%\.claude\statusline\CHANGELOG.md` | the installed bundle's changelog |
| `%LOCALAPPDATA%\claude-statusline\` (or `%XDG_CACHE_HOME%\claude-statusline\`) | `usage-7d.tsv` and `usage-5h.tsv` (percent, reset, observed at), `poll.state`, `last-error` (why the last usage call failed), `merge-error`, and `git\` (per-session git results reused by idle sessions for up to five minutes; one file per session transcript, so a render without a transcript, like the check, makes none) |

## Uninstall

Remove the `statusLine` block (and the `theme` line, if step 4 set it) from
`settings.json`, then delete `%USERPROFILE%\.claude\statusline\`,
`%USERPROFILE%\.claude\themes\dark-ansi-gray.json` and
`%LOCALAPPDATA%\claude-statusline\`. Ask first.
