# Changes

One entry per bundle released, newest first. A first install needs none of
this: `HANDOFF.md` installs the current state. For a person who installed an
earlier copy, the entries newer than their copy say what changed and why.
Tell them, then follow the "Updating an earlier install" section of
`HANDOFF.md`.

## 2026-12-09

- **`install.sh` installs and updates (new).** It runs the tests, compiles
  the program, copies `CHANGELOG.md` next to it, sets `statusLine` in
  `settings.json` (keeping a copy of the file first), installs the theme
  when the person wants it, and renders once to check. Before changing
  anything it stops on what needs the person: the usage part and the theme on
  a first install, a `statusLine` that runs another command, an edited theme
  file. Nothing is compiled or edited by hand any more; `HANDOFF.md` says
  what to ask and how to run it. To update, run `bash install.sh` here.
- **A test no longer fails when a render takes a second.** The test of the
  7-day reset set it exactly 2 days and 1 hour ahead, so a render one second
  later drew `2d0h59m` and failed. It now sets 2 days 1 hour 30 minutes.

## 2026-12-08

- **The program keeps the PATH it is given.** It no longer puts Homebrew's
  folders ahead of the PATH Claude Code passes it, a leftover of the bash
  version, which needed Homebrew's `jq`; it runs `security`, `curl` and
  `git` from that PATH. On a Mac with a `curl` in `/opt/homebrew/bin` or
  `/usr/local/bin`, the tests used to reach that real `curl` instead of
  their stand-in. To update, recompile as step 2 says.
- **The tests no longer need `jq`.** They build their input with `printf`;
  macOS ships `jq` only from 15 on.
- **Clearer install steps.** The check says where to render (inside one of
  the person's git repositories, or a throwaway one after `git init`) and
  that it starts the first usage call; the theme step says why
  `dark-ansi-gray` brightens the connecting words.
- **The installed changelog says which bundle is installed.** Step 2 now
  copies `CHANGELOG.md` next to the program, and "Updating an earlier
  install" reads it; an install without it came from 2026-12-06.
- **The sample output matches a real render** (`!?⇡1`, `2d23h4m`), and the
  theme step tells the person when the theme would switch their whole
  interface to the ANSI palette.

## 2026-12-06

- **First public bundle.** A Swift program compiled at install, replacing
  the bash script it was ported from: the same two lines at about a tenth of
  the time and CPU for an idle session. Adds the 5-hour usage window, drawn
  before the 7-day one when the account reports it, and the context's token
  count in parentheses beside its percent.
