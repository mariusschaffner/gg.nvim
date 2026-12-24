# Git rebase — UI spec

Rebasing rewrites a run of commits: it replays them, one by one, on a new
base, and can reorder, reword, combine or drop them on the way. gg does it
in three places:

1. **The rebase editor**: a screen of the git stack where the plan is
   made, with the resulting history drawn as it is edited. Nothing runs
   until `S`.
2. **The rebase in progress**: a section of the status view while git is
   stopped (a conflict), with continue, skip and abort.
3. **Quick actions**: one key on a commit (fix it up with the staged
   changes, reword it, drop it); each is a rebase planned and started at
   once, without the editor.

Plus: undo the last rebase, a force push that knows about rebases, and
"rebase locally" in the merge request view.

Shared foundation: `docs/detail_views_design_spec.md`, the commit graph of
`docs/git_log_design_spec.md`, the commit popup of
`docs/git_commit_design_spec.md`.

## Words

- **Base:** the commit the replayed commits start from today (exclusive).
- **Onto:** the commit they are replayed on. Rebasing *onto another
  branch* (`main`) moves a branch to the tip of `main`; editing *history
  above a commit* keeps the base and only changes the commits above it.

  ```
  rebase topic onto main:

        X───Y   main                      A───B───X───Y   main
       ╱                       →                       ╲
  A───B───C───D   topic                                 C'──D'   topic
  ```

- **Plan:** one row per commit with an action: `pick`, `reword`,
  `squash`, `fixup`, `drop`. No `edit` and no `exec` rows (decided: not
  in this version).

## Opening the editor

| From | Key | Base / onto | Commits |
|---|---|---|---|
| log, status (recent commits) | `r` on a commit | that commit / that commit | the commits of HEAD above it |
| log, status (recent commits) | `r` on the root commit | — / `--root` | every commit of HEAD |
| branches | `o` on a branch or tag other than the current one | merge base / that ref | `ref..HEAD` |
| `:GG rebase <ref>` | — | as `o` on `<ref>` | |
| `:GG rebase -i <commit>` | — | as `r` on `<commit>` | |
| merge request view, actions menu | `Rebase locally onto <target>` | see "GitLab" | |

The plan starts with every commit on `pick`, so `S` right away is a plain
rebase.

**Refused** (a notice, the editor does not open):

| Case | Message |
|---|---|
| detached HEAD | `Not on a branch: check out a branch first` |
| a rebase, merge, cherry-pick or revert in progress | `A rebase is already in progress · [c] continue in the status` (`merging`, …) |
| the commits contain a merge commit | `The commits contain merges (1a2b3c4 Merge branch 'x'): gg rebases straight histories only` |
| nothing to replay and onto is the base | `Nothing to rebase: topic is up to date with main` |
| `o` on the current branch | `That is the current branch` |

## The editor

A screen of the git stack (detail host: header float, one content box).

```
╭ git › rebase ─────────────────────────────────── topic onto main ╮
 ⎇ topic  5 commits onto a1b2c3d main · 2 pushed to origin/topic ⚠
 1 commit already in main is left out: 7e8f9a0 Fix the build
╰──────────────────────────────────────────────────────────────────╯
╭──────────────────────────────────────────────────────────────────╮
  pick    ● 9f1e2d3  Add the parser                             2h
  fixup   ┃ 7a6b5c4  wip                                        3h
  pick    ● 3c4d5e6  Tests for the parser                       4h
  drop    ╳ 1a2b3c4  debug logging                              5h
  reword  ● 0f9e8d7  Fix a typo in the README               ⇡   6h
          ○ a1b2c3d  main  The base
╰ [p] Pick • [r] Reword • [s] Squash • [f] Fixup • [d] Drop • [J/K] Move ── 1 change · [S] Start ╯
```

### Header

- **Border:** `git › rebase` on the left; `<branch> onto <onto>` (the
  onto's ref name when it has one, else its short sha) on the right, or
  `<branch> · history above 1a2b3c4` when the base is kept.
- **Plan line:** `⎇ topic  N commits onto 1a2b3c4 main`, then
  `· M pushed to origin/topic ⚠` (in the warning colour) when some of the
  commits are on the upstream: rewriting them needs a force push.
- **Left-out line** (only when there are some): commits of the range whose
  change is already in onto (`git cherry`) are not replayed by git; they
  are named here, dim, and not in the plan.
- **Dirty line** (only with local changes): `Local changes are stashed
  during the rebase and restored after (autostash)`.

### Rows

Newest on top, as in the log. One row per commit, then the onto commit as
the last row (dim, not editable).

- **Action** in its own column, 7 cells, coloured per action (`pick`
  normal, `reword` accent, `squash` / `fixup` the squash colour, `drop`
  red).
- **Graph:** the plan's resulting history, recomputed on every change: a
  straight line, since there are no merges. `●` a commit that stays,
  `┃` a commit that folds into the commit below it, `╳` a dropped one.
- **Sha** (yellow), **subject**, **marks**, **age** on the right:
  - `reword`: the new subject, in the accent colour; the old one dim in a
    `was:` line under it when the window is wide enough (≥ 100 columns),
    else on hover in the footer.
  - `squash`: under the target row, the combined subject that was written.
  - `drop`: the row dim and struck through (`GitlabGitRebaseDrop`).
  - `⇡` the commit is on the upstream (pushed).
- Rows moved from their original place get a dim `↕` before the sha.

### Folding rules (newest on top)

- `squash` and `fixup` fold a commit into the **next kept commit below
  it** (older). A run of them folds into the same commit; the graph joins
  them with `┃` down to it.
- `fixup` keeps the target's message; `squash` asks for the combined
  message (see "Messages").
- The bottom row cannot be `squash` / `fixup` (nothing below it to fold
  into): the key says `Nothing below to fold into`.
- Dropping a commit that others fold into: they fold into the next kept
  commit below instead (the graph shows it).

### Keys

| Key | Action |
|---|---|
| `p` | pick |
| `r` | reword: the message popup (see "Messages") |
| `s` | squash into the commit below: the message popup with the messages combined |
| `f` | fixup into the commit below |
| `d` | drop (again: pick) |
| `J` / `K` | move the commit down / up (older / newer); counts work (`3J`) |
| `V` + `p`/`s`/`f`/`d`/`J`/`K` | the same on a visual range of rows |
| `m` | edit the message again (a reword or squash row) |
| `<CR>` / `i` | the diff viewer on the commit |
| `u` / `<C-r>` | undo / redo a change to the plan |
| `X` | reset the plan (every row back to pick, the original order; asks when there are changes) |
| `S` | start the rebase |
| `q` | back (asks `Discard the plan?` when it has changes) |

### Footer

- **Left:** the hints for the row, `[p] Pick • [r] Reword • [s] Squash •
  [f] Fixup • [d] Drop • [J/K] Move • [i] Diff`.
- **Right:** a summary of the plan (`no changes`, `1 change`, `2 dropped ·
  1 squashed · 1 reworded · 2 moved`), then `[S] Start`; `rebasing…`
  while git runs.

### Pane: what changes

A pane beside the plan (the detail views' sidebar, wider on a wide screen
as long as the plan keeps `WAS_WIDTH` columns). It follows the cursor:

```
 After the rebase · 3 files      +42 −7
 ● 3c4d5e6  Tests for the parser
 ┃ 7a6b5c4  wip                   fixup
  M  lua/gg/parser.lua            +30 −5
  A  tests/test_parser.lua           +12
  M  README.md                     +0 −2

 The code
 The same changes, on top of main

 ⚠ 2 files may conflict
   lua/gg/parser.lua
     9f1e2d3 now after 3c4d5e6
   README.md
     changed in main too
```

- **The row's commit:** the commit the row ends up in after the rebase:
  the kept commit, then the commits folded into it in the order git
  applies them, with every file and the line counts summed. A dropped
  row: `Dropped` and the changes that leave the branch.
- **The code:** `Ends the same as now` (history above a commit) or `The
  same changes, on top of main` without drops; else `Drops the changes
  to N files` and one line per dropped commit.
- **May conflict:** the files where git may stop, each with why:
  - two kept commits that change it run in the other order than before
    (`9f1e2d3 now after 3c4d5e6`);
  - a dropped commit changed it and a later kept commit changes it too
    (`2222222 builds on dropped 3333333`);
  - onto a branch: the branch changed it too since the merge base
    (`changed in main too`; `gg.git.diff.files(base, onto)`).
  Without any: `✓ Swapped commits share no file`. These are hints from
  the files touched, not a trial rebase.
- The files come from one `gg.git.log.files` call when the editor opens
  (`Reading the changes…` until then); the plan works without them.
- The header gets a line `⚠ 2 files may conflict · drops the changes to 3
  files` when either is there.
- With the pane open, the footer's last hints give way so the summary
  and `[S] Start` always show.

### Starting (`S`)

1. **Pushed commits:** when the plan rewrites a pushed commit, ask
   `2 of these commits are on origin/topic. Rewriting them needs a force
   push. Start?`
2. The rebase runs (see "Running a rebase"); the footer says `rebasing…`.
3. **Done:** the editor closes; notice `Rebased topic onto main (5
   commits)` (`Rewrote the history above 1a2b3c4`), then `· [P] force push`
   when the branch has an upstream that it diverged from; the status
   reloads.
4. **Stopped** on a conflict: the editor closes, the status shows the
   rebase in progress; notice `Conflict in 3c4d5e6 Tests for the parser:
   resolve it, then [c] continue`.
5. **Failed** to start (git refused): the editor stays with the plan;
   git's message in the footer and as a notice.

## Messages

Every message is written before the rebase starts (decided), in the
commit popup (`gg.ui.git.commit`, same layout and keys) with:

- **reword:** title `● Reword 1a2b3c4`, the commit's message, the side
  pane `What the commit holds` (its changes). `<C-s>` saves the message
  into the plan (`[<C-s>] Save`), it does not commit.
- **squash:** title `● Squash 3 commits into 3c4d5e6`, the messages of
  the target and of the folded commits, oldest first, separated by a blank
  line; side pane: the combined changes. Cancelling the popup leaves the
  row as it was.
- A squash whose target is a reword row writes one message for both.
- The popup shows the subject; the rest of the message is kept as it is.
  With the option `git.commit_body` it has a box of its own
  (`docs/git_commit_design_spec.md`).

## The rebase in progress (status view)

While `rebase-merge` exists, the status view shows a **Rebasing** section
first, above Conflicts:

```
 ▾ Rebasing topic onto main  3/5
    ✓ 9f1e2d3  Add the parser
    ✓ 3c4d5e6  Tests for the parser
    ▶ 0f9e8d7  Fix a typo in the README        conflict · 1 file
    ○ 2b3c4d5  More docs
    ○ 5e6f7a8  fixup  wip
```

- **Title:** `Rebasing <branch> onto <onto>` and `done/total` (commits,
  not lines of git's todo: gg's own message steps are hidden).
- **Rows:** `✓` done (dim), `▶` the commit git stopped at, `○` still to
  do, with the action when it is not `pick`. The stopped row says why on
  the right: `conflict · N files`, or `nothing left to commit` when the
  resolution made it empty.
- The head line ends with `· rebasing 3/5` (today: `· rebasing`).
- A rebase started outside gg (with `edit` or `exec` lines, by the user
  in a terminal) is shown the same way; its `edit` / `exec` rows are shown
  as they are. gg does not plan them, but continues them.

### Keys while rebasing

| Key | Where | Action |
|---|---|---|
| `c` | anywhere | continue (instead of commit). With unresolved conflicts it refuses: `Resolve 1 conflicted file first ([s] marks it resolved)` |
| `s` | Rebasing section | skip the stopped commit (asks: `Skip 0f9e8d7 Fix a typo? Its changes are lost`) |
| `x` | Rebasing section | abort: back to where the branch was before (asks: `Abort the rebase? topic goes back to 1a2b3c4`) |
| `<CR>` / `i` | a commit row | the diff viewer on the original commit |

- Footer hints on the section: `[c] Continue • [s] Skip • [x] Abort`;
  everywhere else `[c] Continue` replaces `[c] Commit`.
- `C` (amend) stays: amending the stopped commit is allowed.
- `:GG rebase continue`, `:GG rebase skip`, `:GG rebase abort` do the same
  from anywhere (aliases of `:GG continue|skip|abort`, which follow any
  operation in progress: `gg.git.operation`, `ui/git/operation`).
- After a continue that stops again: notice `Conflict in …` as above. After
  the last commit: notice `Rebased topic onto main (5 commits)`.

## Quick actions

On a commit row of the log and of the status view's recent commits:

| Key | Action |
|---|---|
| `F` | **Fix up** the commit with the staged changes. HEAD: `commit --amend --no-edit`. Older: a commit of the staged changes, then a rebase that folds it into the commit. Nothing staged: `Nothing staged · stage the changes to fold into 1a2b3c4` |
| `w` | **Reword**: the reword popup, then (HEAD: `commit --amend --only`; older: a rebase with that one reword) |
| `d` | **Drop**: asks `Drop 1a2b3c4 subject?`, then a rebase without it |

- The same refusals as the editor (detached, in progress, merges above the
  commit). A commit that is not on the current branch (log `--all`):
  `1a2b3c4 is not on topic`.
- A pushed commit asks first, as `S` does.
- Local changes are kept (autostash). After a rebase of an older commit
  they come back unstaged, as git restores them; `w` on HEAD (an amend of
  the message only) leaves the staged changes staged.
- The screen the action ran from reloads (the log or the status).
- Done: notice `Fixed up 1a2b3c4` (`Reworded`, `Dropped`); a conflict
  stops like any rebase.
- Footer hints on a commit row add `[r] Rebase from here • [F] Fix up •
  [w] Reword • [d] Drop`, in the log and the status alike.

## Undo the last rebase

- `gu` in the status view and the log, `:GG rebase undo`.
- Available when the current branch's last reflog entry is the end of a
  rebase (`rebase (finish)`, `rebase -i (finish)`): asks `Undo the rebase?
  topic goes back to 1a2b3c4 (before "rebase onto main")`, then `reset
  --keep` to the branch's previous position (`topic@{1}`), which keeps
  local changes and refuses when they would be overwritten.
- Otherwise: `The last change to topic was not a rebase`.
- Done: notice `topic is back at 1a2b3c4`.

## Pushing after a rebase

`P` in the status view, when the branch has diverged from its upstream
(`↑n ↓m`, both non-zero):

- asks `topic has diverged from origin/topic (↑2 ↓3). Force push? Only if
  origin/topic is still at 5d6e7f8`, then pushes with
  `--force-with-lease=topic:<upstream sha as last fetched>`
  and `--force-if-includes`.
- A rejected lease: `origin/topic changed since the last fetch: [f] fetch
  and look first`.
- Without divergence `P` is unchanged.

## GitLab: rebase locally (merge request view)

The actions menu of an open merge request offers `Rebase locally onto
<target>` when the repository of the current directory has the merge
request's project as a remote (`gg.ui.git.gitlab.remote_for`). Shown
first when the merge request needs a rebase.

1. The source branch must be the current branch: otherwise `Check out
   <source> first` with the menu's `Check out locally` next to it.
2. Fetch the target branch from that remote (notice `Fetching main…`).
3. Open the rebase editor onto `<remote>/<target>`, as `o` does.
4. After the rebase, the done notice offers the force push (`[P]` in the
   status); gg never force-pushes without that confirmation.

GitLab's server-side rebase is not offered (decided: local only).

## Running a rebase

`gg.git.rebase.start(root, plan)` runs one `git rebase -i`:

- **Command:** `git -c rebase.autoSquash=false -c rebase.abbreviateCommands=false
  -c rebase.missingCommitsCheck=ignore rebase -i --empty=drop
  [--autostash] (--onto <onto> <base> | --root | <base>)`.
- **The todo** is written by gg, oldest first, with full shas, and handed
  to git by the sequence editor (`GIT_SEQUENCE_EDITOR` set, for this command
  only, to copy gg's file over git's todo). Mapping:

  | Plan | Todo |
  |---|---|
  | pick | `pick <sha>` |
  | drop | `drop <sha>` |
  | fixup | `fixup <sha>` |
  | reword | `pick <sha>` then `exec git commit --amend --only --no-verify --cleanup=whitespace -F <file>` |
  | squash | `fixup <sha>` (each folded commit), then the same `exec` on the target |

  So git never opens an editor and every message is the one written in
  the popup. The message files live in `<git dir>/gg-rebase/` and are
  removed when no rebase is in progress (on done, abort, and on the
  status reload).
- **Continue:** `git rebase --continue` with `GIT_EDITOR=true` (keeps the
  stopped commit's message). Skip: `--skip`. Abort: `--abort`.
- **State:** `gg.git.rebase.state(root)` reads `rebase-merge/` (`head-name`,
  `onto`, `done`, `git-rebase-todo`, `stopped-sha`) into `{ branch, onto,
  done = steps, todo = steps, stopped = sha|nil }`; gg's `exec` steps are
  folded into the step before them. Parsed by a pure parser
  (`gg.git.parse.rebase`) tested on recorded files
  (`tests/fixtures/git/rebase`).
- **Errors:** a stop on a conflict is not an error: `start` / `continue`
  return `{ stopped = true, conflict = true }`. Git refusing to start is a
  `git` / `conflict` error with git's message.
- Every rebase command is a write (queued) and `slow` (the `exec`s can run
  hooks): `git.remote_timeout`.

## Modules

| Module | Pure | What |
|---|---|---|
| `gg.git.resources.rebase` | | `start`, `continue`, `skip`, `abort`, `state`, `undo_target` |
| `gg.git.parse.rebase` | ✓ | parse `rebase-merge` files; build the todo from a plan |
| `gg.ui.git.rebase.model` | ✓ | the plan: actions, moves, folding, undo/redo, summary, validation |
| `gg.ui.git.rebase.render` | ✓ | header and rows, the plan's graph, the pane |
| `gg.ui.git.rebase.effect` | ✓ | what the plan does to the code: the commit a row ends up in, dropped changes, where git may stop |
| `gg.git.parse.numstat` | ✓ | `--raw --numstat -z`: the files of a commit or a diff |
| `gg.ui.git.rebase.view` | | the editor screen |
| `gg.ui.git.operation.progress` | ✓ | the status section's rows (any operation in progress) |

`model`, `render`, `effect` and `progress` join the pure list in
`test_architecture.lua`.

## Highlights

`GitlabGitRebasePick`, `GitlabGitRebaseReword`, `GitlabGitRebaseSquash`,
`GitlabGitRebaseDrop` (strikethrough), `GitlabGitRebaseMoved`,
`GitlabGitRebaseDone`, `GitlabGitRebaseStopped`, all `default = true`
links.

## Out of this version

`edit` and `exec` rows in the editor, rebasing merges
(`--rebase-merges`), GitLab's server-side rebase.
