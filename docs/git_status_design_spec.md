# Git status — UI spec

Shared foundation: `docs/detail_views_design_spec.md` (header float over a
content box, gray borders, footer hints `[<key>] <description>`). Opened by
`:GG` (or `:GG status`) in the repository of the current buffer, else of the
current directory. It is the bottom screen of its own stack: every other git
screen (diff, log, branches, blame) is pushed on top of it, `q` goes back,
`Q` closes everything.

## Header

- **Border:** `git › <repository name>` on the left; the root path (with
  `~`) on the right.
- **Branch line:**

  | State | Line |
  |---|---|
  | on a branch with an upstream | `⎇ main → origin/main  ↑2 ↓1` (only the non-zero arrows; `✓ up to date` when both are 0) |
  | on a branch without one | `⎇ main  no upstream` |
  | upstream gone | `⎇ main → origin/main  gone` |
  | detached | `⎇ detached at 1a2b3c4` |
  | no commit yet | `⎇ main  no commits yet` |

- **Head line:** `1a2b3c4 subject · 2 hours ago` of HEAD (dim), when there
  is a commit.
- During a merge, rebase, cherry-pick or revert the head line ends with
  `· merging` (etc.).
- **GitLab line** (only when a remote is a project on a configured host,
  and on a branch): `!12 Title · ✓ passed` (the open MR and its head
  pipeline), `No merge request · ◐ running (1a2b3c4d)` (the branch's
  latest pipeline; its sha when it is not HEAD), `GitLab: loading…` the
  first time, `GitLab: <error>` dimmed. A reload keeps the old values
  until the new ones come.

## Content

Sections in this order, each only when it has items, each with its count:

```
 ▾ Conflicts 1
  ▸ UU  c.txt
 ▾ Untracked 2
  ▸ ?   new.txt
  ▸ ?   dir/
 ▾ Unstaged 2
  ▾ M   a.txt                                        +1 −1
    @@ -8,3 +8,3 @@ function foo() ──────────────────────
     8  8   a
     9    - local b = 1
        9 + local b = 2
    10 10   c
  ▸ D   gone.txt
 ▾ Staged 2
  ▸ A   b.txt
  ▸ R   old.txt → renamed.txt
 ▾ Stashes 1
    stash@{0}  On main: wip
 ▾ Recent commits 3
    ○─╮ 1a2b3c4  Merge branch 'topic'                 2h
    │ ● 5d6e7f8  The topic's commit                   3h
    ●─╯ 9a0b1c2  subject                              4h
```

- **File rows:** `▸` (`▾` while the inline diff is shown, dim), the status
  letter (git's X for staged, Y for unstaged, both for conflicts, `?` for
  untracked), coloured (A green, D red, M/T yellow, R/C blue, U red), then
  the path (`old → new` for renames). With the diff shown, the lines added
  and removed on the right (`+1` green, `−1` red).
- **Recent commits:** the commits of HEAD in topological order, as many as
  fit in the window below the other sections (at least 10; more are read
  when the window grows),
  with the commit graph of the log (`docs/git_log_design_spec.md`): short
  sha (yellow), subject, age on the right. Ref decorations before the
  subject. Against the upstream like the log: the commits not pushed
  branch away, up to 5 commits not pulled come down from the top into
  HEAD; the cursor starts on HEAD, not on them.
- **Clean tree:** `Nothing to commit, working tree clean` under the header
  when there are no file sections.
- **Section headers** fold with `za`; the fold state survives refreshes.
- **Inline diff** (`<Tab>` or `=` on a file row): the file's hunks under its
  row, starting under the status letter. Each hunk has a header: the range
  (hunk colour), the function it is in (`GitlabGitHunkSection`) and a rule
  to the right edge (`GitlabGitHunkRule`). Each line: the old and the new
  line number (dim, right-aligned, at least 2 digits), the sign, the text;
  added and removed lines are tinted edge to edge, the characters that
  changed in a replaced line are marked. Unstaged rows show the worktree
  diff, staged rows the index diff. `<Tab>` again (on the file or any line
  of its diff) hides it and puts the cursor back on the file.

## Keys

| Key | Where | Action |
|---|---|---|
| `s` | file / section header / inline hunk / visual lines | stage (a section header: every file in it) |
| `u` | staged file / Staged header / inline hunk / visual lines | unstage |
| `x` | unstaged file / untracked file / inline hunk / visual lines / stash | discard (asks first; untracked files are deleted; a stash is dropped) |
| `S` / `U` | anywhere | stage everything / unstage everything |
| `<Tab>` / `=` | file / inline diff line | show / hide the inline diff |
| `<Tab>` / `=` | section header | fold the section (as `za`) |
| `<CR>` / `i` | file | the diff viewer on that section, at the file |
| `<CR>` / `i` | stash / commit | the diff viewer on the stash / commit |
| `o` | file | edit the file (closes the screens) |
| `c` | anywhere | commit: the commit popup (`docs/git_commit_design_spec.md`) |
| `C` | anywhere | amend the last commit |
| `a` / `A` | stash | apply / pop |
| `Z` | anywhere | stash every change, untracked files included (asks for a message; `z` would shadow `za`) |
| `b` | anywhere | branches |
| `B` | tracked file | blame |
| `l` | anywhere | log |
| `f` / `p` / `P` | anywhere | fetch / pull (fast-forward) / push; the first push of a branch offers a merge request |
| `gm` / `gx` | anywhere | the branch's merge request in gg (none: the creation popup) / in the browser |
| `gp` | anywhere | the branch's pipeline |
| `R` | anywhere | refresh |

A key on a row it does not apply to says why (e.g. `Unstage it first ([u])`
for `x` on a staged file).

Footer hints follow the row under the cursor (they change on cursor
moves, only when the kind of row changes), then `[c] Commit` while
something is staged and `[P] Push`:

| Row | Hints |
|---|---|
| untracked / unstaged file | `[s] Stage • [x] Discard` (`Delete` for untracked) `• [<Tab>] Diff` (`Hide diff` while shown) `• [i] Diff view` |
| staged file | `[u] Unstage • [<Tab>] Diff • [i] Diff view` |
| conflicted file | `[o] Resolve • [s] Mark resolved` |
| inline diff line | `[s] Stage hunk • [x] Discard hunk • [V] Select lines • [<Tab>] Hide diff • [o] Edit here` (staged: `[u] Unstage hunk`) |
| section header | `[s] Stage all • [x] Discard all` / `[u] Unstage all` / `[Z] Stash` / `[l] Log`, then `[<Tab>] Fold` |
| stash | `[i] Diff • [a] Apply • [A] Pop • [x] Drop` |
| commit | `[i] Diff • [l] Log`, `• [gm] Merge request` with a GitLab project |

## Refresh

- After every action of this screen.
- On `BufWritePost` and `FocusGained` (debounced, 200 ms) while the screen
  is on top; while it is covered the refresh waits until it is shown again.
- When a screen above it changed the repository (`stack:changed("git")`).
- The cursor stays on the same file (by section and path) when it is still
  there, else on the same line number.

## Remote actions

Fetch, pull and push show a notice when they start, git's last progress
line while they run (at most every 200 ms), and the result. Push without an
upstream pushes with `-u` to `origin` (after asking when the remote is not
`origin`). Errors use git's message (`Push rejected: fetch first` for a
`conflict`, `Authentication failed: configure a credential helper` for
`auth`).

## Data

- `gg.git.status.get` (porcelain v2), `gg.git.stash.list`,
  `gg.git.log.list` (10 commits), `gg.git.repo.git_dir` (merge/rebase state).
- Inline diffs: `gg.git.diff.worktree` / `gg.git.diff.index` with `paths`.
- Actions: `gg.git.stage.*`, `gg.git.stash.*`, `gg.git.remote.*`.
