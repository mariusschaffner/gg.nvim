# Future ideas: what gg is still missing as a git client

A list of git features gg does not have yet, with context and a first idea
of how each could fit into the existing layers. Nothing here is decided:
every item still needs its own design spec (like
`git_rebase_design_spec.md`) before it is implemented, and the keys named
below are suggestions only.

Order of the sections = suggested priority.

---

## 1. Merge

**Why:** the most common way to integrate a branch besides rebase. Today
a merge has to be started outside Neovim; once started, the status
follows it and the merge layout resolves its conflicts.

**UI ideas**

- **Branches view:** `m` on a branch merges it into the current branch. A
  small choice popup (`ui/components/select`) offers:
  - merge (default: fast-forward if possible, else a merge commit);
  - `--no-ff` (always a merge commit);
  - `--ff-only`;
  - `--squash` (stage everything, then the commit popup opens with git's
    squash message).
- **Merge message:** reuse the commit popup with git's prepared message
  (`MERGE_MSG`) so the message can be edited before the merge commit, like
  the rebase messages are written up front.
- **Header:** before starting, show "3 commits from topic, 1 behind" (from
  `rev-list --left-right --count`). If it would be a fast-forward, the
  confirm says so.
- **Status while merging:** already there: the status shows a merge in
  progress, `c` commits it once the conflicts are resolved, `x` aborts.
- **Merge requests:** "Merge target into source locally" as the opposite
  of "Rebase locally onto target", for teams that merge instead of rebase.

**Git layer** (`gg.git.merge`)

- `start(root, { rev, ff = "auto"|"no"|"only", squash?, message? })`:
  - Run with `GIT_EDITOR=true`, or `-m` / `-F <file>` when a message is
    given, so git never prompts.
  - A conflict is a *result*
    (`{ stopped = true, conflict = true, state }`), not an error, the same
    as `rebase.start`.
- `abort(root)`; continuing = `commit --no-edit` or `commit -F`.
- Preview: `rev-list --left-right --count HEAD...rev` and
  `merge-base --is-ancestor` for the fast-forward check.
- Errors: "Already up to date" is a notice, not an error. "Not possible to
  fast-forward" with `--ff-only` maps to `conflict` with a clear message.

---

## 2. Cherry-pick and revert

**Why:** cheap to add on top of `gg.git.operation` (an operation in
progress is already shown and continued / skipped / aborted from the
status), and both are common: backporting a fix, undoing a commit that
is already pushed.

**UI ideas**

- **Log:** a key on a commit (or a visual range) cherry-picks it onto the
  current branch, and another reverts it (keys to decide; `r`, `w`, `d`
  and `F` are taken on commit rows).
- **Choosing a range:** a range of commits in another branch's log (log of
  a branch from the branches view, or `:GG log --all`) is picked in
  oldest-first order.
- **Options:** a small choice popup for `-x` (record the origin) and "no
  commit" (stage only).
- **Conflicts:** stop like rebase; the status already shows
  "Cherry-picking 2/3", and the merge layout resolves the conflicts.

**Git layer** (`gg.git.sequence` or two small resources)

- `cherry_pick(root, shas, { record_origin?, no_commit? })` and
  `revert(root, shas, { no_commit? })`.
- Both run `--no-edit` / with `GIT_EDITOR=true`.
- Merge commits need `-m 1`: refuse them first (like rebase does) and maybe
  support `-m` later.
- The state in progress is `gg.git.operation.state` already.

---

## 3. Reset to a commit

**Why:** "move my branch to here" is a daily operation: throw away local
commits, or squash the last few by hand. Rebase undo already does a
`reset --keep`, but there is no general reset.

**UI ideas**

- **Log:** a key on a commit opens a choice:
  - soft: keep the changes staged;
  - mixed: keep the changes unstaged;
  - keep: like hard, but refuses to overwrite local changes;
  - hard.
- **Hard:** always asks, names how many commits and local changes would be
  lost, and suggests the reflog (5) as the way back.
- **Status:** on a staged / unstaged file, "reset to HEAD" already exists
  as unstage / discard. Nothing new is needed there.

**Git layer:** `gg.git.reset(root, rev, mode)`. With `keep`, a "would be
overwritten" refusal maps to `conflict`.

---

## 4. Tags

**Why:** releases and GitLab pipelines that run on tags. gg lists tags (in
the branches view and as refs in the log) but cannot create or push them.

**UI ideas**

- **Branches view:** its Tags section gets each tag's message and
  whether it is on the remote.
- **Creating:** from a commit in the log or a branch, create a lightweight
  or annotated tag. The annotated message reuses the commit popup.
- **Removing and pushing:**
  - delete a tag, locally and/or on the remote;
  - push one tag, or all tags (asks).
- **GitLab:** after pushing a tag, a notice with the pipeline it started
  (the same as "MR after a push" in `ui/git/gitlab.lua`). Creating a
  release could follow later through `gg.gitlab`.

**Git layer**

- `gg.git.tags`:
  - `create(root, name, rev, { message? })`;
  - `delete(root, name)`;
  - `list(root)`, with annotation and tagger, from `for-each-ref` with
    `%00`.
- `remote.push` gets a refspec form for tags (`refs/tags/<name>`); delete
  on the remote with `push --delete`.
- Names are checked with `check-ref-format`, and options are rejected as
  everywhere else.

---

## 5. Reflog

**Why:** the safety net for every rewrite: "where was my branch before
that reset / rebase / amend". The rebase undo is a special case of it.

**UI ideas**

- **Opening it:** `:GG reflog [ref]` or a key in the log opens a list
  shaped like the log: the action (commit, amend, rebase finish, reset,
  checkout, pull), the commit, and the relative time.
- **On an entry:**
  - `<CR>` shows the commit's diff;
  - a key resets the current branch there (`reset --keep`, asks);
  - a key creates a branch from it (recovers "lost" commits).
- **Generalised undo:** `gu` could become "undo the last change to the
  branch" for any reflog action, not only rebases. It would show what it
  undoes ("amend", "reset", "rebase") before asking.

**Git layer:** `gg.git.reflog.list(root, ref, { skip, per_page })` from
`log -g -z --format=%H%x1f%gD%x1f%gs%x1f%ct…`, parsed by a pure
`parse/reflog.lua`, with pages like `log.list`.

---

## 6. The history of a line

**Why:** "how did this line get like this". Blame names the last commit
of a line; the file's history (`:GG log %`, `l` in the status or in
blame) shows every change of the file. Between the two: the history of a
line or a range of lines.

**UI ideas**

- **From blame:** a key on a line (or a visual range in the file) opens
  the log of those lines (`log -L <start>,<end>:<path>`), newest first.
- **On a commit:** `<CR>` shows the diff of those lines only, and `[c` /
  `]c` step through it, like the file's history.

**Git layer:** `log.list` gets `lines = { path, first, last }` (`-L`,
which git does not combine with `--follow` or other paths); its output
has a diff after each commit, to be parsed apart from the commit fields.

---

## 7. Comparing any two refs

**Why:** the rest of "comparing two refs". A branch is compared with
the current one (`d` in the branches view) and commits selected in the
log are diffed, but any two refs can only be compared with
`:GG diff a..b` / `a...b`.

**UI ideas**

- **Branches view:** a second key picks both sides (the row, then any
  branch or tag from a select).
- **Log:** mark one commit, then a key on another commit diffs the two,
  for commits too far apart to select in visual mode.

---

## Later / niche

- **Worktrees:**
  - list them, create one for a branch or MR (`worktree add`), and open
    `:GG` in another;
  - pairs well with "check out MR" for reviewing without stashing;
  - git layer: `worktree list --porcelain -z`.
- **Bisect:**
  - a guided flow on the log: mark good and bad commits;
  - the status shows "Bisecting: 3 steps left", with keys for good, bad
    and skip, and the result commit opens when done;
  - `bisect run <cmd>` as an option.
- **Submodules:**
  - show their status (changed commit, dirty) as rows in the status;
  - update and init;
  - open `:GG` inside one;
  - `status --porcelain=v2` already reports submodule states, which we
    parse but do not show.
- **Remotes:**
  - add, remove, rename and set-url from a small "Remotes" list;
  - rarely needed, so a `:GG remote` command may be enough.
- **Commit signing:**
  - show the signature state in the log (`%G?`);
  - signing itself is just git config (`commit.gpgsign`), so it works
    already as long as no passphrase prompt is needed (the runner never
    prompts).
- **Partial commit by line in a file buffer:**
  - stage or unstage hunks from the buffer itself (gutter signs + keys),
    like gitsigns;
  - may be out of scope if people use gitsigns next to gg.
