# Git log, branches and blame — UI spec

All three are screens pushed on the git stack (`q` back). They use the
detail host: a header float and one content box.

## Log (`l` in the status view, `:GG log [rev]`)

- **Border:** `git › log` on the left; the revision (`HEAD`, `main..topic`)
  on the right.
- **Header:** the branch line of the status view.
- **Rows:**

  ```
   1a2b3c4  ● HEAD → main  origin/main  Subject of the commit      Test User   2h
  ```

  short sha (yellow), the decorations (current branch and `HEAD` in the
  accent colour, remote branches dim, tags in the tag colour), the subject,
  the author and the age on the right. Merge commits are dim.
- **Paging:** 100 commits at a time; the last row says `[P] more` while there
  are more; `P` loads the next page below.
- **Keys:** `<CR>` / `i` the diff viewer on the commit (its own changes,
  against its first parent); `y` copies the full sha; `b` branches; `R`
  reload.

## Branches (`b`, `:GG branches`)

- **Sections:** `Local` (current branch first, marked `●`), `Remote`,
  `Tags`.
- **Local rows:** name, upstream with `↑n ↓m` / `gone`, subject, age.
- **Keys:**

  | Key | Action |
  |---|---|
  | `<CR>` | switch to the branch (a remote branch: create the local tracking branch) |
  | `n` | new branch from the row (asks for the name), and switch to it |
  | `r` | rename (local) |
  | `x` | delete (local, asks first; an unmerged one asks again to force) |
  | `u` | set the upstream (a choice of remote branches) |
  | `l` | log of the row |

## Blame (`:GG blame`)

- The current buffer's file, at its current text (unsaved changes count as
  `Not committed yet`).
- **Rows:** `1a2b3c4 Test User  2h │ <line text>` — one line per file line;
  consecutive lines of the same commit show the commit only on the first.
  Each commit gets a stable colour from the user palette.
- The cursor starts on the buffer's cursor line.
- **Keys:** `<CR>` / `i` the diff viewer on the line's commit; `y` copies its
  sha; `R` reload.
