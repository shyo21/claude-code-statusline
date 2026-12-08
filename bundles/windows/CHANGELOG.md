# Changes

One entry per bundle released, newest first. A first install needs none of
this: `HANDOFF.md` installs the current state. For a person who installed an
earlier copy, the entries newer than their copy say what changed and why.
Tell them, then follow the "Updating an earlier install" section of
`HANDOFF.md`.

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
