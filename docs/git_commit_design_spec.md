# Git commit — UI spec

The commit message is written in the composer
(`gg.ui.components.composer`, the same one comments use), docked at the
bottom of the status view's content box.

## Opening

- `c` in the status view: commit the index. With nothing staged it refuses:
  `Nothing staged · [s] stages the file under the cursor`.
- `C`: amend the last commit, the composer seeded with its message. Allowed
  with nothing staged (reword). Refused before the first commit.

## While writing

- **Title:** `Commit · 3 files staged` or `Amend 1a2b3c4`.
- **Placeholder:** `commit message · the first line is the subject`.
- The staged files' inline diffs open while the composer is open (the staged
  diff is what is being committed) and close again afterwards, unless they
  were open before.
- `<C-s>` commits; `<Esc>` (normal mode) or leaving the composer cancels and
  keeps nothing.
- The message is passed to git on stdin, cleaned with `--cleanup=whitespace`
  (lines starting with `#` are kept).

## Result

- Success: notice `Committed 1a2b3c4 subject`; the composer closes; the
  status refreshes.
- Failure (a hook, nothing to commit): notice with git's message; the
  composer stays open with the text.
