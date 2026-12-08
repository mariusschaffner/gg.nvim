# Git commit — UI spec

The commit message is written in a popup in the design of the creation
popups (`docs/creation-views-spec.md`, the K4 popup): `gg.ui.create.popup`
driven by the definition in `gg.ui.git.commit.view`, with a side pane for
what the commit takes. It is a screen of the git stack, on top of the
status view.

## Opening

- `c` in the status view, or `:GG commit`: commit the index. With nothing
  staged it refuses: `Nothing staged · [s] stages the file under the cursor`.
- `C`: amend the last commit. Allowed with nothing staged (reword). Refused
  before the first commit.

## Layout

The popup takes 84 % of the editor (at least 60 x 14). From 130 columns
on, the title and body take the left 42 % and the side pane the rest, over
the whole height; on a narrower screen the side pane is below the body
(the body gets 40 % of the rows under the title).

```
╭ ● Commit ⎇ main ───── 31/50 ╮  ╭ Staged changes ──── 2 files  +4 −1 ╮
│ fix(prod): variable format… │  │ Staged · 2 files             +4 −1 │
╰─────────────────────────────╯  │   M   prod/main.tf           +1 −1 │
╭ [i] Edit ───────────── Body ╮  │   A   prod/casr.tf              +3 │
│  1 The body: why, and what  │  │                                    │
│  2 to know.                 │  │ M  prod/main.tf ───────────────────│
╰ [<Tab>] Next box ── [<C-s>] ╯  │ @@ -1,6 +1,6 @@ variable "x" ──────│
                                 ╰────────────────────────────────────╯
```

| Float | Border title (left / right) | Footer (left / right) |
|---|---|---|
| Subject (1 line) | `● Commit ⎇ <branch>` or `● Amend 1a2b3c4 ⎇ <branch>` in `GitlabCreateCommit` / the subject's length `31/50`: dim up to 50, `GitlabCreateCountLong` past 50, `GitlabCreateCountTooLong` past 72 | — |
| Body | `[i] Edit` / `Body` | `[<Tab>] Next box • [<Esc><Esc>] Cancel` / `[<C-s>] Commit` (`Amend`), `committing…` while git runs, the error after a failure |
| Side pane (read-only) | `Staged changes` (amend: `What the commit holds`) / `N files  +A −D` | — |

- **Placeholders:** subject `subject · what the commit does, in one line`;
  body `body · why, and anything worth knowing (optional)`.
- **Side pane:** per group (`Staged`; for an amend also `Already in
  1a2b3c4`, the commit's own changes) its title with the file count and
  the lines added and removed, then one row per file: status letter
  (coloured), path (`old → new` for renames), `+A −D` on the right. Below,
  every file's diff: a rule with the letter and the path, then the hunks
  as in the status view's inline diff (`gg.ui.git.hunks`: hunk header with
  the function and a rule, old and new line numbers, tinted lines, the
  changed characters marked). `Loading…` while git runs; `Nothing staged`
  (amend: `Nothing staged · the files stay as they are`).

## While writing

- The cursor starts in the subject, in insert mode. For an amend the
  subject and body hold HEAD's message (split at the first blank line);
  the cursor is at the end of the subject.
- `<Tab>` / `<S-Tab>` (normal mode; in the subject also in insert mode):
  subject → body → side pane. `<CR>` in the subject goes to the body.
- `<C-s>` (normal and insert mode) commits. Without a subject it refuses:
  `Write a subject: what the commit does`, on the subject float.
- `<Esc><Esc>` closes; when something was written it asks
  `Discard changes?` first.

## Result

- The message is `subject` alone, or `subject`, a blank line and the body.
  It is passed to git on stdin, cleaned with `--cleanup=whitespace` (lines
  starting with `#` are kept).
- Success: the popup closes, notice `Committed 1a2b3c4 subject` (`Amended
  …`); the status reloads.
- Failure (a hook, nothing to commit): the popup stays with the text; git's
  message in the body's border and as a notice (`Commit failed: …`).
