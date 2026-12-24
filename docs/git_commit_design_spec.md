# Git commit — UI spec

The commit message is written in a popup in the design of the creation
popups (`docs/creation-views-spec.md`, the K4 popup): `gg.ui.create.popup`
driven by the definition in `gg.ui.git.commit.view`, without a body (unless
the option `git.commit_body` is on) and with a pane of what the commit takes. It is a screen of the git stack, on
top of the status view.

## Opening

- `c` in the status view, or `:GG commit`: commit the index. With nothing
  staged it refuses: `Nothing staged · [s] stages the file under the cursor`.
- `C`: amend the last commit. Allowed with nothing staged (reword). Refused
  before the first commit.

## Layout

The popup takes 84 % of the editor (at least 60 x 14): the commit message
float (one line) on top, the changes below it, as wide, over the rest.

```
╭ ● Commit ⎇ main ────────────────────────────────────────────── 31/50 ╮
│ fix(prod): variable formatting                                       │
╰──────────────────────────────────────────────────────────────────────╯
╭ Staged changes ────────────────────────────────────── 2 files  +4 −1 ╮
│ Staged · 2 files                                               +4 −1 │
│   M   prod/main.tf                                             +1 −1 │
│   A   prod/casr.tf                                                +3 │
│                                                                      │
│ M  prod/main.tf ─────────────────────────────────────────────────────│
│ @@ -1,6 +1,6 @@ variable "x" ────────────────────────────────────────│
│  3    - default = "a"                                                │
│     3 + default = "b"                                                │
╰ [<Tab>] Message ⇄ changes • [<Esc><Esc>] Cancel ───── [<C-s>] Commit ╯
```

| Float | Border title (left / right) | Footer (left / right) |
|---|---|---|
| Message (1 line) | `● Commit ⎇ <branch>` or `● Amend 1a2b3c4 ⎇ <branch>` in `GitlabCreateCommit` / its length `31/50`: dim up to 50, `GitlabCreateCountLong` past 50, `GitlabCreateCountTooLong` past 72 | — |
| Changes (read-only) | `Staged changes` (amend: `What the commit holds`) / `N files  +A −D` | `[<Tab>] Message ⇄ changes • [<Esc><Esc>] Cancel` / `[<C-s>] Commit` (`Amend`), `committing…` while git runs, the error after a failure |

- **Placeholder:** `commit message · what the commit does, in one line`.
- **Changes:** per group (`Staged`; for an amend also `Already in
  1a2b3c4`, the commit's own changes) its title with the file count and
  the lines added and removed, then one row per file: status letter
  (coloured), path (`old → new` for renames), `+A −D` on the right. Below,
  every file's diff: a rule with the letter and the path, then the hunks
  as in the status view's inline diff (`gg.ui.git.hunks`: hunk header with
  the function and a rule, old and new line numbers, tinted lines, the
  changed characters marked). `Loading…` while git runs; `Nothing staged`
  (amend: `Nothing staged · the files stay as they are`).

## While writing

- The cursor starts in the message, in insert mode (for an amend at the
  end of the commit's subject).
- There is no body by default. An amend keeps the commit's body as it is;
  the changes pane says so on its first line: `The message's body (2 lines)
  stays as it is`. The rebase's reword and squash popups do the same.
- With `git.commit_body = true` all of them have a body box (optional,
  markdown) between the message and the changes; an amend, a reword and a
  squash fill it with the body there is. The hints and the submit state are
  on its border, and `<Tab>` goes through the three.
- `<Tab>` / `<S-Tab>` (normal mode; in the message also in insert mode),
  `<CR>` in the message: between the message and the changes.
- `<C-s>` (normal and insert mode) commits. Without a message it refuses:
  `Write the commit message`, on the message float.
- `<Esc><Esc>` closes; when something was written it asks
  `Discard changes?` first.

## Result

- The message is the line written (an amend: that line, a blank line and
  the commit's body). It is passed to git on stdin, cleaned with
  `--cleanup=whitespace`.
- Success: the popup closes, notice `Committed 1a2b3c4 subject` (`Amended
  …`); the status reloads.
- Failure (a hook, nothing to commit): the popup stays with the text; git's
  message in the changes' bottom border and as a notice (`Commit failed:
  …`).
