# AGENTS.md

Standalone public repository (`shyo21/claude-code-statusline`) holding the
complete source of the Claude Code status line bundles for macOS and Windows.
Every file packaged into the release zips lives directly under `bundles/`.

- **Readers.** Everything under `bundles/` is read only by the recipient's
  agent: write it in English, for an agent. Root `README.md` (English) and
  `README.ko.md` (Korean) are public-facing for humans and must stay in sync.
- **Layout.**
  - `bundles/shared/`: files in both bundles (`FEEDBACK.md`, `theme/`).
  - `bundles/macos/`: `statusline.swift`, its tests, the installer
    (`install.sh` runs `install.py`), and the agent docs.
  - `bundles/windows/`: `statusline.cs`, its tests, the installer
    (`install.ps1`, Windows PowerShell 5.1 and ASCII only), and the agent
    docs.
  - `build.py` packages `bundles/` into
    `dist/<date>/claude-code-statusline-<os>.zip` with no dependencies. A
    file under `bundles/` that no zip includes fails the build.
- **Same lines, native code.** Both programs draw the same two lines from the
  same input and keep the same cache files; how they do it follows the OS.
  A behavior change lands in both programs in the same change, with both
  test suites passing: the macOS one on a Mac, the Windows one on Windows.
  Never edit `statusline.cs` or the PowerShell tests without running them on
  Windows.
- **Nothing extra to install.** macOS compiles with the Command Line Tools'
  `swiftc` (which `git` needs anyway); Windows with the `csc.exe` of the
  .NET Framework built into Windows. A new requirement needs a stated reason:
  a measured performance gain, or nothing works without it.
- **Per render cost.** Every open session runs the program every few
  seconds. Start processes with `posix_spawn` on macOS (Foundation's
  `Process` costs more than a whole render) and avoid loading assemblies on
  Windows (`System.Net.Dns` cost 10 ms). Measure before and after a change to
  the render path.
- **C# 5 only.** `csc.exe` of .NET Framework 4.x accepts C# 5: no string
  interpolation, `?.`, expression-bodied members or tuples. Write non-ASCII
  characters as `\u` escapes; csc reads a file without a byte order mark in
  the system code page.
- **Tests.** `bash bundles/macos/statusline.test.sh` and
  `powershell -NoProfile -ExecutionPolicy Bypass -File bundles/windows/statusline.test.ps1`.
  Both compile the program into a temporary folder and run it against their
  own cache, credentials and a `curl` stand-in.
- **Build and releases.** `python3 build.py` writes the zips under
  `dist/<date>/`, `<date>` being the newest entry of that bundle's
  `CHANGELOG.md`. `dist/` is gitignored; publish the zips as assets on a
  GitHub Release tagged `<date>`.
- **Changelog.** Every change a recipient must act on gets a dated entry in
  each affected bundle's `CHANGELOG.md`.
- **Installers.** The installers do every install and update step and stop
  (exit 2, `STOP`/`NEXT`) on what needs the person: the agent docs only say
  what to ask and how to run them. A change to what gets installed lands in
  both installers. Check an installer change by running it in an isolated
  home (`HOME` on macOS, `USERPROFILE` on Windows) through a first install, a
  rerun that changes nothing, and each stop.
- **Releasing.** The maintainer fixes on a branch, tests, installs the built
  zip on their own machines with the installer, checks it, then merges and
  releases. Merging changes nothing on any machine.
- **Feedback and PRs (`bundles/shared/FEEDBACK.md`).** Agents help file
  GitHub Issues and optional linked PRs, scrubbing personal values and
  getting explicit permission first. Never commit third-party private data
  or `dist/` zips.
- **Commits.** `<type>: <Korean noun-phrase title>`, body in 해라체.
