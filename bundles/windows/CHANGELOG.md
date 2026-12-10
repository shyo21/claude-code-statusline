# Changes

One entry per bundle released, newest first. A first install needs none of
this: `HANDOFF.md` installs the current state. For a person who installed an
earlier copy, the entries newer than their copy say what changed and why.
Tell them, then follow the "Updating an earlier install" section of
`HANDOFF.md`.

## 2026-12-11

- **An update skill, `claude-code-statusline-update` (new).** Asked to
  update the status line, an agent runs this skill: `fetch.ps1` reads what
  the installer recorded, asks GitHub for the latest release, downloads this
  OS's zip into a temporary folder, checks it against the SHA-256 GitHub
  publishes, and compares its build id with the installed one. With nothing
  new it says so and the installer does not run; otherwise the agent follows
  that folder's "Updating an earlier install" without asking again. The
  installer puts the skill in `<Claude config>/skills/` and keeps the
  bundle's build id (`build.json`, written by `build.py`) in
  `%USERPROFILE%\.claude\statusline\build.json`, so a same-day re-release
  counts as new. It stops on an edited file of the skill (`-Yes skill`).
  Tell the person this update is the last one by hand: from now on, asking
  an agent to update the status line is enough.

## 2026-12-09

- **`install.ps1` installs and updates (new).** It runs the tests, compiles
  the program, copies `CHANGELOG.md` next to it, sets `statusLine` in
  `settings.json` (keeping a copy of the file first, and writing it with
  two-space indents), uses the short path when the profile folder has a
  space, installs the theme when the person wants it, and renders once to
  check. Before changing anything it stops on what needs the person: the
  usage part and the theme on a first install, a `statusLine` that runs
  another command, an edited theme file. A program a session is drawing with
  is moved aside instead of failing the update. Nothing is compiled or
  edited by hand any more; `HANDOFF.md` says what to ask and how to run it.
  It runs on the Windows PowerShell built into Windows.
- **A test no longer fails when a render takes a second.** The test of the
  7-day reset set it exactly 2 days and 1 hour ahead, so a render one second
  later drew `2d0h59m` and failed. It now sets 2 days 1 hour 30 minutes.

## 2026-12-08

- **Clearer install steps.** The check says where to render (inside one of
  the person's git repositories, or a throwaway one after `git init`) and
  that it starts the first usage call; the theme step says why
  `dark-ansi-gray` brightens the connecting words.
- **The installed changelog says which bundle is installed.** Step 2 now
  copies `CHANGELOG.md` next to the program, and "Updating an earlier
  install" reads it; an install without it came from 2026-12-06.
- **A profile path with a space works.** Step 3 now uses the path's short
  (8.3) form there: Git Bash cut the unquoted path at the space and drew
  nothing. Checked under Git Bash, Windows PowerShell and PowerShell 7. If
  an earlier install's `statusLine` command has a space, set it to the short
  form as step 3 says.
- **The check works in a folder with a Korean or other non-ASCII name** under
  Windows PowerShell 5.1: it now sets UTF-8 first. Without it the program
  got a garbled folder and drew no branch.
- **Smaller fixes.** The tests' need for git is in the requirements, the
  Nerd Font check runs before installing, the theme step creates the themes
  folder and tells the person when the theme would switch their whole
  interface to the ANSI palette, step 1 works when started from Git Bash,
  and the sample output matches a real render.

## 2026-12-06

- **First public bundle.** A C# program compiled at install with the
  `csc.exe` that ships with Windows, drawing the same two lines as the macOS
  bundle, 5-hour usage window included.
