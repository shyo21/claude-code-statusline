# Claude Code status line bundle (Windows)

This folder is written for a coding agent (Claude Code or similar). The
person hands you the whole folder; nothing in it is meant for them to read.

It installs a two-line status line for Claude Code from this repository
(`https://github.com/shyo21/claude-code-statusline`): the directory and git
state on the first line; model, context, prompt cache and usage limits on the
second. The program is compiled here from `statusline.cs` with the C#
compiler that ships with Windows (`csc.exe`); nothing else is installed.

- First install: follow `HANDOFF.md` from the top.
- The person installed an earlier copy: follow the "Updating an earlier
  install" section of `HANDOFF.md`, which says how to find the installed
  bundle's date.

If an install or update fails, requires adapting steps for this machine, or the
person wants to share results, `FEEDBACK.md` guides opening a GitHub Issue
(`https://github.com/shyo21/claude-code-statusline/issues`) and an optional
linked PR after scrubbing personal values and getting explicit permission.

Talk to the person in their language, and ask before anything `HANDOFF.md`
marks as hard to undo.
