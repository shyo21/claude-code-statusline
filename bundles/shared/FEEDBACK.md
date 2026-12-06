# Feedback via GitHub Issues and PRs (ask first)

This bundle is maintained at
`https://github.com/shyo21/claude-code-statusline`. If something breaks, needs
local adaptation, or the person wants to share results, you can open a
**GitHub Issue** and, when a verified general-purpose fix is warranted, an
optional **linked PR**.

## Core rules

- **Ask before posting anything.** Always show the person the exact title,
  body, diff, and any files to be shared first, and get their explicit
  permission before opening an issue or a PR. On a no, stop here.
- **Remove personal values first.** Scrub user names, home paths,
  company/organisation folders, host names, IP addresses, Windows SID,
  session UUIDs, conversation titles, tokens/keys/passwords/emails, and
  private project names from everything you share (issue text, diffs, logs,
  attachments, commits, PRs). Status line output pasted as an example shows
  the user, host and directory names: replace them too.
- **Issue first, PR optional.** Open a GitHub Issue first so the context is
  recorded. If you also have a verified, general-purpose fix or doc
  improvement (not personal-taste changes and never committing `dist/` or
  personal files), you may ask the person's permission to open a PR linked to
  that issue (e.g. `Closes #<n>` or `Refs #<n>`).

## When to offer

- Proactively offer when an install or update fails, stops partway, the
  tests fail, or the install needs local adaptations (path differences, a
  terminal without a Nerd Font, a missing compiler).
- On a clean install with nothing to adapt, only draft feedback if the person
  asks.

## Format (flexible)

There is no strict format—use normal GitHub Issue and PR features freely
(Markdown, code blocks, diffs, attached logs, screenshots, or files, as long
as personal values are scrubbed). As a rough starting point, including the
following helps:

```markdown
### Environment
- OS / version:
- Terminal and its font:
- Claude Code version, and whether Git Bash is installed (Windows):
- Bundle date (from CHANGELOG.md):
- Test result (`statusline.test.sh` / `statusline.test.ps1`):

### What happened
- Summary of what worked, failed, or needed adaptation.

### Details (optional)
- Relevant error output, `diff -u`, or attached sanitized files.
```

## How to submit

- **When direct posting is available** (for example an authenticated `gh` CLI
  where `gh auth status` exits 0, or a GitHub MCP tool):
  - **Issue:** After the person approves the exact content, open it directly
    (e.g. `gh issue create --repo shyo21/claude-code-statusline --title "<title>" --body-file "<file>"`)
    and print the URL. If the person also wants to attach files (such as logs
    or screenshots), let them attach those in the browser on the created
    issue.
  - **Optional linked PR:** After the issue exists and the person approves,
    fork and branch (`gh repo fork shyo21/claude-code-statusline --clone`), apply only
    the general-purpose fix, verify with `python3 build.py` (and relevant
    tests), show the full `git diff` plus PR title/body for explicit approval,
    then run `gh pr create --repo shyo21/claude-code-statusline` and clean up the
    temporary clone.
- **When direct posting is unavailable** (no `gh`, not logged in, no network,
  or the person prefers posting manually): show the prepared title and body
  (or save a local temporary file if long) and guide them to submit at
  `https://github.com/shyo21/claude-code-statusline/issues/new`.
