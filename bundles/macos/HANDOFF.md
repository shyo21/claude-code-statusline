# Claude Code status line on macOS: agent brief

You are installing a status line for Claude Code on this Mac for the person
you work with. The folder holds the program's source (`statusline.swift`),
its tests (`statusline.test.sh`), and a Claude Code theme
(`theme/dark-ansi-gray.json`). You compile the program here; nothing is
downloaded. It was built and tested on an Apple Silicon Mac with Claude Code
2.1.337. Check each step on this machine anyway, and tell the person what you
could not verify.

## What the person gets

Two lines under the prompt, refreshed every few seconds:

```
user@host in repo/sub/dir on <branch icon> main !?⇡1 +12 -3
Opus 5.5 high at █████    62% (124.2k) caching ↓120.0k ↑3.0k (29m) using █        12% (2h29m) ███▎     41% (2d23h4m)
```

- Line 1: user and host, the directory (repository name plus the path inside
  it, last three parts), the git branch with its flags (`+` staged, `!`
  modified, `?` untracked, `✘` deleted, `⇡`/`⇣` ahead/behind), and lines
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
- Merge into `~/.claude/settings.json`; never overwrite it. Keep a copy of it
  before the first edit.
- Talk to the person in their language. This brief is in English only because
  you are its reader.
- If a step fails or needs adapting for this Mac, offer `FEEDBACK.md`.

## Tell the person before installing

The usage part reads Claude Code's own login token from the macOS Keychain
(`security find-generic-password -s 'Claude Code-credentials'`) and calls
`GET https://api.anthropic.com/api/oauth/usage`, the endpoint Claude Code's
`/usage` screen uses. This endpoint is not a documented API. It is called only
when no session has brought a fresher value for five minutes or a reset time
has passed, at most once every five minutes across all sessions, and it backs
off after a failure. The token goes to `curl` on stdin, never in its
arguments. Ask whether to go on. If the person does not want this, stop
here: there is no switch to turn it off.

## Requirements

| What | Why | Check |
|---|---|---|
| macOS with the Command Line Tools | `swiftc` compiles the program; `git` comes from the same package, so a Mac where `git` works already has them | `swiftc --version` |
| Claude Code with status line support | the session JSON the program reads; a field an older version does not send (effort, cache expiry, usage) is left out of the line | `claude --version` |
| A Nerd Font in the terminal | the branch glyph (U+F418) | `printf '\xef\x90\x98\n'` shows a branch icon, not a box |

Nothing else is installed. If `swiftc` is missing, `xcode-select --install`
installs the Command Line Tools; that is the person's call.

## Install

1. **Test.** In this folder: `bash statusline.test.sh`. It compiles the
   program into a temporary folder and runs it against its own cache, git
   repository and stand-ins for `security` and `curl`; the person's cache,
   Keychain and network are not touched. It ends with `N passed, 0 failed`.
2. **Compile.**

   ```sh
   mkdir -p ~/.claude/statusline
   swiftc -O -swift-version 5 -o ~/.claude/statusline/claude-statusline statusline.swift
   cp CHANGELOG.md ~/.claude/statusline/
   ```

   The copy of `CHANGELOG.md` tells a later update which bundle is installed.

3. **Settings.** If `~/.claude/settings.json` already has a `statusLine`, show
   it to the person and ask before replacing it; keep the old block in the
   backup. Then set:

   ```json
   "statusLine": {
     "type": "command",
     "command": "~/.claude/statusline/claude-statusline",
     "padding": 0,
     "refreshInterval": 5
   }
   ```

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

   ```sh
   mkdir -p ~/.claude/themes
   cp theme/dark-ansi-gray.json ~/.claude/themes/
   ```

   and set `"theme": "custom:dark-ansi-gray"` in `~/.claude/settings.json`.
   If they already use a custom theme, tell them what it would replace.
5. **Check.** Render once by hand from inside a git repository: one of the
   person's projects, or a throwaway folder after `git init` (the unzipped
   bundle is not one):

   ```sh
   echo '{"cwd":"'"$PWD"'","model":{"display_name":"Test"}}' | ~/.claude/statusline/claude-statusline
   ```

   Two lines, the first naming this directory and its branch. Then ask the
   person to look at the status line in Claude Code. A running session
   picks up the changed `statusLine` setting by itself, so nothing needs a
   restart. The usage part appears after the next response.

   This render is live: with no usage value cached yet, it also starts the
   first usage call in the background (the Keychain read and request that
   "Tell the person before installing" describes).

Report what you installed and how you checked it.

## Updating an earlier install

Read the entries of `CHANGELOG.md` newer than the installed copy,
`~/.claude/statusline/CHANGELOG.md`, and tell the person what changed. An
install without that copy came from the 2026-12-06 bundle, the only earlier
one. Then run step 1 and step 2 (compile, then copy `CHANGELOG.md`; the new
binary replaces the old one in place, and running sessions pick it up at
their next redraw), and apply any settings change the entries name. Report what you
replaced.

## Where things are

| Path | Holds |
|---|---|
| `~/.claude/statusline/claude-statusline` | the program |
| `~/.claude/statusline/CHANGELOG.md` | the installed bundle's changelog |
| `~/.cache/claude-statusline/` (or `$XDG_CACHE_HOME/claude-statusline/`) | `usage-7d.tsv` and `usage-5h.tsv` (percent, reset, observed at), `poll.state`, `last-error` (why the last usage call failed), `merge-error`, and `git/` (per-session git results reused by idle sessions for up to five minutes; one file per session transcript, so a render without a transcript, like the check, makes none) |

## Uninstall

Remove the `statusLine` block (and the `theme` line, if step 4 set it) from
`~/.claude/settings.json`, then delete `~/.claude/statusline/`,
`~/.claude/themes/dark-ansi-gray.json` and `~/.cache/claude-statusline/`.
Ask first.
