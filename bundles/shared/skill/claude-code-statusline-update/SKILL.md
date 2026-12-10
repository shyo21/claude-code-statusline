---
name: claude-code-statusline-update
description: Updates claude-code-statusline, the two-line status line for Claude Code, to its latest GitHub release on this machine. Use only when the person asks to update the status line (claude-code-statusline) or to check it for a new version ("상태줄 업데이트해 줘", "update claude-code-statusline"). Not for updating Claude Code itself or any other tool, and never on your own initiative.
---

# claude-code-statusline-update

Brings this machine's status line up to the latest release. This skill only
finds, downloads and checks the release; how to install it is in the
release's own `HANDOFF.md`, so a newer release's steps apply at once.

1. **Check.** `fetch.py` (macOS) or `fetch.ps1` (Windows) sits beside this
   file in `~/.claude/skills/claude-code-statusline-update/` (under
   `%USERPROFILE%` on Windows, or under `CLAUDE_CONFIG_DIR` when that is
   set). Run it:

   ```sh
   python3 ~/.claude/skills/claude-code-statusline-update/fetch.py
   ```

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.claude\skills\claude-code-statusline-update\fetch.ps1"
   ```

   It reads what the installer recorded in `~/.claude/statusline/`, asks
   GitHub for the latest release, downloads this OS's zip into a new
   temporary folder, checks it against the SHA-256 GitHub publishes for it,
   and compares it with what is installed. Its last line is the result:

   - `CURRENT: <why>`: nothing to install, and nothing it downloaded is
     left. Tell the person and stop.
   - `NEW: <folder>`: a release that differs from the installed one is
     unzipped in `<folder>`. Go on with step 2.
   - `FAILED: <why>` (exit 1): tell the person why and stop. Nothing was
     installed.

2. **Install.** Follow the section "Updating an earlier install" of
   `<folder>/HANDOFF.md`, with `<folder>` as the bundle folder. It says how
   to run the installer, how to tell the person what changed, and what to do
   where it stops. The person asked for the update, so run the installer
   without asking again; ask only where it stops.

3. **Clean up.** Once the installer has printed `DONE`, delete the folder
   `fetch` printed on its `TEMP:` line. If the update could not finish,
   leave it and tell the person where it is.
