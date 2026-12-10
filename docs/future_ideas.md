# Future ideas: what gg is still missing as a git client

A list of git features gg does not have yet, with context and a first idea
of how each could fit into the existing layers. Nothing here is decided:
every item still needs its own design spec (like
`git_rebase_design_spec.md`) before it is implemented, and the keys named
below are suggestions only.

Already there, for reference:

- **Screens:** status, log, branches, the diff viewer, the commit popup
  and the rebase editor; blame as a gitsigns-like column beside the file.
- **Remotes:** fetch, pull and push, including a force push with a lease.
- **Stashes:** stash a file, a selection, a section or everything; apply,
  pop, drop, rename a stash or make a branch from it (section 9).
- **Housekeeping:** merged and gone branches marked and cleaned up with
  `X`; fetch with `--prune` (section 10).
- **Branches:** create, rename, delete, switch, set the upstream.
- **Operations:** rebase, and any merge, cherry-pick or revert in progress
  can be continued, skipped or aborted from the status (section 0).
- **Conflicts:** resolved in the diff viewer's merge layout (section 2).
- **Diffs:** `:GG diff a..b`; commits selected in the log or the status
  shown as one diff; a branch compared with the current one; a Commits
  pane to narrow such a diff to one commit (section 7).
- **File history:** `:GG log %`, `[c` / `]c` through its changes
  (section 8).
- **GitLab:** the MR and pipeline of the branch, and checking out an MR.

Order of the sections = suggested priority.

**State:**

| # | Idea | State |
|---|---|---|
| 0 | Operation in progress model | done |
| 1 | Merge | open |
| 2 | Resolving conflicts | done |
| 3 | Cherry-pick and revert | open |
| 4 | Reset to a commit | open |
| 5 | Tags | open |
| 6 | Reflog | open |
| 7 | Comparing two refs | done |
| 8 | File history | done, except the history of a line (`log -L`) |
| 9 | More stash control | done |
| 10 | Branch housekeeping | done |

---

## 0. A shared "operation in progress" model (groundwork) — done

> Implemented: `gg.git.operation` (`state`, `continue`, `skip`, `abort`;
> parser `gg.git.parse.operation`), `ui/git/operation/` (`progress` pure,
> `init` the actions), the status's operation section for every kind and
> `:GG continue|skip|abort`. Merges, cherry-picks and reverts started
> outside gg already show and can be followed from the status; starting
> them from gg is sections 1 and 3. The notes below are the original
> plan.

Merge, cherry-pick, revert and rebase all stop on a conflict and need
continue / skip / abort. Rebase already has the pieces for this:

- `gg.git.rebase.state`;
- the "Rebasing" section in the status (`ui/git/rebase/progress.lua`);
- `c` to continue, `s` to skip and `x` to abort;
- "stopped" notices.

Before adding the others, generalise them instead of copying them three
times.

- **Git layer:** a `gg.git.operation` resource (or `repo.operation`)
  - `state(root)` returns
    `{ kind = "rebase"|"merge"|"cherry_pick"|"revert", ... } | false`.
  - It reads `MERGE_HEAD`, `CHERRY_PICK_HEAD`, `REVERT_HEAD`,
    `sequencer/todo` and `rebase-merge/` from the git dir.
  - `continue` / `skip` / `abort` dispatch to the right git command.
  - The status already reports an `operation`, but only as a word. This
    would make it a model with progress.
- **UI:**
  - `ui/git/rebase/progress.lua` becomes `ui/git/operation/progress.lua`
    (pure), and the status section's title changes with the kind:
    "Merging topic into main", "Cherry-picking 2/5", "Reverting 1a2b3c4".
  - The keys stay the same for every kind (`c` / `s` / `x`).
  - `:GG continue|skip|abort` work for whatever is in progress;
    `:GG rebase continue` stays as an alias.
- **Tests:** record `.git` state files of each kind into
  `tests/fixtures/git/operation/<kind>/`, like `rebase/stopped`.

---

## 1. Merge

**Why:** the most common way to integrate a branch besides rebase. Today
you have to leave Neovim for it, and a merge in progress shows up in the
status only as conflicts.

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
- **Status while merging:** "Merging topic into main" section listing the
  incoming commits; `c` commits the merge once conflicts are resolved,
  `x` aborts (`merge --abort`).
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

## 2. Resolving conflicts — done (`docs/git_resolve_design_spec.md`)

> Implemented: `gg.git.conflict` (list, versions, take a side, remove,
> restore; gg's own merging commands ask for `zdiff3` / `diff3`) and the
> diff viewer's merge layout (`ui/diff/merge.lua`, `conflict`, `align`;
> `ui/git/resolve.lua` the git source): ours and theirs on top, the file's
> own buffer below, `co` / `ct` / `cb` / … per conflict, `gs` to mark
> resolved. `<CR>` on a conflict in the status, `:GG resolve [path]`. The
> notes below are the original idea.

**Why:** the biggest remaining gap. gg lists conflicted files and lets you
mark them resolved, but the resolving itself happens in the raw buffer
with `<<<<<<<` markers.

**Two levels, shippable separately**

1. **Quick resolution (small)**
   - **Whole file:** on a conflicted file in the status, `o` takes ours and
     `t` takes theirs. Implementation: `checkout --ours|--theirs -- <path>`,
     then `add`.
   - **One hunk:** in a file with markers, `co` / `ct` / `cb` / `cn` take
     ours / theirs / both / none for the hunk under the cursor (the same
     idea as vim-fugitive or git-conflict.nvim). This is a pure text
     operation on the buffer: parse the markers (`<<<<<<<`, `|||||||` for
     diff3, `=======`, `>>>>>>>`) in a pure module (`gg.diff`-style,
     tested headless), then replace the lines.
   - Highlight ours / theirs / base regions with highlight groups
     (`default = true` links).
   - `]x` / `[x` jump between conflicts.
2. **Three-way view (bigger)**
   - **Layout:** three windows, ours | result | theirs, with the base
     optional (`:1:`, `:2:`, `:3:` index stages via
     `show :2:<path>` / `:3:<path>`). The diff viewer already has
     unified and side-by-side modes and a files tree; a "merge" layout
     would be a third mode driven by a spec, so it stays independent of
     git.
   - **Keys:** pick a side per hunk into the result, edit the result
     freely, and write + `add` with one key.
   - **Files tree:** shows only the conflicted files, marking the ones
     already resolved.
   - **Where it opens:** `<CR>` on a conflicted file in the status (today
     that opens the file).

**Git layer**

- `gg.git.conflict.versions(root, path)` returns the base, ours and theirs
  contents (stages 1–3; a missing stage means add/add or delete/modify,
  which needs its own message).
- `gg.git.conflict.take(root, paths, "ours"|"theirs")`.
- **Note:** during a rebase, "ours" is the branch being rebased onto and
  "theirs" is your commit. The UI should label the sides by name
  ("main" / "1a2b3c4 change a") instead of "ours/theirs", taking the names
  from the operation state.

---

## 3. Cherry-pick and revert

**Why:** cheap to add once the operation model (0) exists, and both are
common: backporting a fix, undoing a commit that is already pushed.

**UI ideas**

- **Log:** a key on a commit (or a visual range) cherry-picks it onto the
  current branch, and another reverts it (keys to decide; `r`, `w`, `d`
  and `F` are taken on commit rows).
- **Choosing a range:** a range of commits in another branch's log (log of
  a branch from the branches view, or `:GG log --all`) is picked in
  oldest-first order.
- **Options:** a small choice popup for `-x` (record the origin) and "no
  commit" (stage only).
- **Conflicts:** stop like rebase and show in the status as
  "Cherry-picking 2/3".

**Git layer** (`gg.git.sequence` or two small resources)

- `cherry_pick(root, shas, { record_origin?, no_commit? })` and
  `revert(root, shas, { no_commit? })`.
- Both run `--no-edit` / with `GIT_EDITOR=true`.
- Merge commits need `-m 1`: refuse them first (like rebase does) and maybe
  support `-m` later.
- State from `CHERRY_PICK_HEAD` / `REVERT_HEAD` / `sequencer/todo`.

---

## 4. Reset to a commit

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
  lost, and suggests the reflog (6) as the way back.
- **Status:** on a staged / unstaged file, "reset to HEAD" already exists
  as unstage / discard. Nothing new is needed there.

**Git layer:** `gg.git.reset(root, rev, mode)`. With `keep`, a "would be
overwritten" refusal maps to `conflict`.

---

## 5. Tags

**Why:** releases and GitLab pipelines that run on tags. gg lists tags (in
the branches view and as refs in the log) but cannot create or push them.

**UI ideas**

- **Branches view:** a "Tags" section (or tab) with each tag's message,
  its date, and whether it is on the remote.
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

## 6. Reflog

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

## 7. Comparing two refs — done

> Done: commits selected in visual mode (`V`, then `<CR>`) in the log and
> the status's recent commits open as one diff, from the bottom commit's
> parent to the top one, or the two compared directly when they are not
> on one line of history. `d` on a branch or tag in the branches view
> compares it with the current branch (`current...branch`). A diff of
> several commits has a Commits pane below the files: `<CR>` narrows it
> to one commit, `[c` / `]c` step through them (`ui/git/compare.lua`,
> `ui/git/source.lua`, `:help gg-ui-git-compare`). Not done: picking both
> sides of a branch compare freely (`:GG diff a...b`-style from a key);
> `:GG diff a..b` covers it.

**Why:** "what is on my branch that is not on main" is the same question
as a merge request's diff, but asked locally before pushing.
`:GG diff a..b` already works; it just cannot be reached from the
screens.

**UI ideas**

- **Branches view:** a key on a branch compares it with the current branch
  (`current...branch`, three dots = since the merge base). A second key
  could pick both sides.
- **Log:** mark one commit, then a key on another commit diffs the two.
- **The diff viewer:** a "Commits" pane listing the commits in the range
  (`log a..b`), next to the files tree, where `<CR>` narrows the diff to
  one commit.

**Git layer:** `diff.revs` already exists. Add a `merge_base` option
(`a...b`) and `log.list` with a range rev.

---

## 8. File history — done (`:help gg-ui-git-history`)

> Done: `:GG log %` (or a path) and `l` in the blame column open the log
> of the file across renames (`log.list` `follow`: each commit's `path` /
> `old_path`; drawn as one line, git keeps no parents with `--follow`).
> `<CR>` shows the commit limited to the file, and `[c` / `]c` step through
> its changes in the diff viewer (instead of whole versions in one
> window). Still open: the history of a line from blame (`log -L`).

**Why:** "how did this file get like this". Blame answers it per line;
the file's history answers it per change.

**UI ideas**

- **Opening it:** `:GG log %` (or a key in a file buffer, or in blame)
  opens the log filtered to the file, following renames (`--follow`).
- **On a commit:** `<CR>` opens the diff viewer on that commit, limited to
  the file.
- **Stepping through versions:** a "time machine" mode steps through the
  versions with `[c` / `]c` in one window
  (`show <sha>:<path>`), with the commit summary in the border.
- **From blame:** "the history of this line" (`log -L`) as a later
  extension.

**Git layer:** `log.list` already takes `paths`. Add `follow = true`
(only valid with one path) and `show.file` at a rev, which exists.

---

## 9. More stash control

**Done.** `Z` in the status stashes the file under the cursor, the
selected files or a section (untracked; unstaged with `keep_index`;
staged with `--staged`), always with a message prompt. On a stash, `n`
makes a branch from it and `r` renames it (`gg.git.stash.branch`,
`gg.git.stash.rename`). See `:help gg-ui-git-status`.

**Why:** the UI stashes everything. The git layer already supports
`paths` and `keep_index`.

**UI ideas**

- **In the status:**
  - stash the files of the selection or of a section ("stash only the
    unstaged changes" = `keep_index`);
  - include untracked files;
  - give the stash a message (prompt).
- **On a stash:**
  - show its diff (exists);
  - "branch from stash" (`stash branch <name> <stash>`), useful when
    applying conflicts;
  - rename (drop + store with a new message).

**Git layer:** `stash.branch(root, name, index)`, plus the `push` options
that exist already.

---

## 10. Branch housekeeping

**Done.** The branches view marks local branches `default`, `merged`
(into the default branch, `gg.git.refs.default`) and, with a GitLab
project, `!12 merged` (only when the merged MR ends at the branch's tip,
so a branch that got new commits is not touched). `X` deletes the
merged, MR-merged and gone branches after one confirm that lists them;
the unmerged ones are forced. `f` there fetches with `--prune`;
elsewhere `:GG fetch --prune` or the option `git.fetch_prune`. See
`:help gg-ui-git-branches`.

**Why:** after merge requests are merged, local branches pile up.

**UI ideas**

- **Branches view:**
  - mark branches whose upstream is gone (`[gone]` from
    `for-each-ref --format=%(upstream:track)`);
  - mark branches already merged into the default branch;
  - a key deletes all marked branches after one confirm that lists them.
- **Fetch:** fetch with `--prune` as an option.
- **GitLab:** mark branches whose MR is merged (we know the MR of a
  branch already).

**Git layer:** `refs.list` gets `upstream_gone` / `merged` (from
`for-each-ref --merged <default>`), and `remote.fetch` gets `prune`.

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
