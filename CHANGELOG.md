# Changelog

## Unreleased

### Breaking

- Neovim 0.11 or newer is required. `vim.system` of Neovim 0.10 now and
  then loses what a process printed, so a log could come up empty.
- New default keys, in groups with a menu (`:help gg-ui-menus`). The option
  names stay, so your own `keymaps` keep working (one key: no menu). Git:
  `cc` / `ca` commit / amend (`c`, `C`); stash `Zz`, `Za`, `Zp` and the new
  `Zd` drop, `Zr` rename, `Zb` branch (`Z`, `a`, `A`, `x`, `r`, `n`);
  branches `bb`, `bn`, `br`, `bd` or `x`, `bu`, `bc` (`b`, `n`, `r`, `x`,
  `u`, `X`); rebase `rr`, `ro`, `rf`, `rw`, `rd`, `ru` (`r`, `o`, `F`, `w`,
  `d`, `gu`); compare `dc`, `dw`, `dm` (`d`, `D`, `m`); log view `va`, `vo`
  (`a`, `o`); merge request, pipeline, browser `mm`, `mp`, `mb` (`gm`,
  `gp`, `gx`). Comments, on the Activity tab and in the review: `cc` comment
  (`i`), `cr` reply (`gc`), `ce` / `cd` edit / delete (`gE`, `gD`), `cx`
  resolve (`gX`); in the review also `cf` on the whole file, `cl` go to a
  thread, `cs` submit (`gs`). Detail views: fields `et`, `ea`, `er`, `el`, `em`, `eb`,
  `es`, `ed`, `ex` (`gt`, `ga`, `gr`, `gl`, `gM`, `gB`, `gs`, `gd`, `gb`);
  actions `a` (`A`); from an issue `cb`, `cm` (`gb`, `gP`).
- `:GG` and `:Gitlab` open in a tab page of their own instead of over the
  editor, and stay when the focus leaves them. `window = "float"` is the
  old behaviour.

### Added

- A dashboard of the projects you work on (`:help gg-ui-dashboard`,
  `docs/dashboard_design_spec.md`): one tile per clone below a folder with
  its branch, changes, commit activity and pipeline, and what waits for you
  there (failed pipelines, reviews, mentions, assignments, your merge
  requests); a filter for the names; `i` opens the project's tables, `s` its
  git status, `<Tab>` the tile's items, `x` marks a to-do as done. `:Gitlab`
  opens it outside a repository (in one it shows the project, as before),
  `:GG dashboard` anywhere, with the new option `projects` for the folders.
  New: `require("gg.ui").dashboard()`, keymaps `tile_*` and `todo_done`,
  highlight groups `GitlabInbox*`, `GitlabDashboardActivity` and
  `GitlabDashboardMatch`.
- `:Gitlab` in a directory that is not in a repository takes the project of
  the current file.
- A diff of one file has no files pane, in every diff view (git diffs, the
  review, the merge layout): the diff gets the room, and `<Tab>` opens the
  pane when it is needed.
- `<CR>` on a file in the Changes tab of a merge request opens the review
  with that file alone; `gd` opens it with every file.
- The Changes tab of a merge request marks the files in conflict with a
  badge, and `i` on one resolves them in your clone: a menu asks whether to
  merge the target branch or to rebase onto it, the conflicts open in the
  merge layout, and once they are resolved gg offers to push (`:help
  gg-ui-detail-mr-conflicts`). New in the git layer: `gg.git.merge.start()`
  and `gg.git.merge.conflicts()`.
- The merge requests table has a State badge in place of the diff bar:
  approved, waiting for review, changes requested, open threads, conflict,
  draft, … (`:help gg-ui-mrs`). `gg.gitlab.merge_requests.summaries()`
  returns `checks` (approvals and threads) for it, and `R` asks again for
  the cells of open merge requests.
- gg lives in an ordinary window, its boxes drawn inside it (`:help
  gg-ui-windows`): put a file beside it, switch tabs, resize it, `:edit`
  over it and come back with `<C-o>`. New option `window` ("tab", the
  default, "current", "split", "vsplit", "float"), command modifiers
  (`:vertical GG log`), `git.log_window` for the log alone, and the new
  keymap `jump_back`. The same screen opened again shows the window that is
  there; the log follows HEAD when it is entered again.
- Menus for keys that belong together, and `?` (new keymap `help`) for every
  key of a screen (`:help gg-ui-menus`). The hints show what fits. New in
  them: `ro` in the log and the status rebases onto a branch picked from a
  list, `dw` in the log compares a commit with a branch or tag.
- A change made in a detail view shows in the tables below at once (they
  still load again behind it), and an issue, merge request, milestone or
  pipeline opened again from the same picker is there at once while it
  loads.
- Branches stand out in the log (`:help gg-ui-git-log`): each lane of the
  graph has one colour, commits and lines, with bigger dots (`●` / `○`),
  and the branches and tags are labels in a column of their own, tied to
  their commit by a line; the branch checked out is filled and shows its
  commits not pushed. A branch deleted after its merge keeps its name (from
  the merge's message) as plain text; one of unknown name is muted. In a log
  of every branch the current one keeps the first lane. A first row shows
  the changes in the working tree (`<CR>`: their diff). `vo` (new keymap
  `git_log_order`) orders the commits by date, with a line between the
  days, and back. The lane colours are picked so that they differ in the
  colourscheme. The status's recent commits look the same. New
  highlight groups `GitlabGitLabel*` and `GitlabGitLogRule`;
  `GitlabGitGraphLine` now is the muted lanes (default Comment). New
  option `date_order` of `gg.git.log.list` and `list_all`.
- The rebase editor shows what actually changes (`:help
  gg-ui-git-rebase`): a pane beside the plan with the commit the row
  under the cursor ends up in (folded commits included, files and line
  counts summed), the changes dropped commits take out of the branch,
  and the files where git may stop on a conflict: commits that change a
  file now in the other order, a later commit on a file a dropped commit
  changed, a file the target branch changed too. The header says how
  many files may conflict. New `gg.git.log.files` and
  `gg.git.diff.files` (the files changed with their line counts, without
  the diffs).
- New option `git.commit_body` (default false): a box for the message's
  body in the commit popup and in the rebase's reword and squash popups
  (`:help gg-ui-git-commit`). Without it the reword and squash popups no
  longer show the body either; one that is there is kept.
- New option `confirm_close` (default false): `q` on the last screen and `Q`
  ask "Close gg?" first.
- Editing in the review's diff (`:help gg-ui-review-edit`): `gL` (new
  keymap `toggle_edit`) shows the file's own buffer in the diff box, the
  diff and the threads drawn around it, so a comment is fixed where it
  is. Lines changed in the buffer are pending (a `~` sign, highlight
  groups `GitlabDiffPending` and `GitlabDiffPendingLine`, a count in the
  border) until they are committed. `gC` (new keymap `commit_push`)
  saves the edited files, stages them, opens the commit popup and pushes
  the commit; the review reloads once GitLab has the new head. Needs the
  repository on the merge request's source branch.
- The split detail view (`:help gg-ui-detail-split`): an issue opens with
  its merge request below it, a merge request with its issue above it. The
  partner is the merge request whose source branch is named after the
  issue (`<iid>-...`), or the issue the merge request's branch is named
  after; when no branch says, a list offers the issue's related merge
  requests, or the issues the merge request closes (`<Esc>`: no split).
  The merge request's half drops the readiness strip from its header.
  `gS` (new keymap `toggle_detail_split`) closes or opens the other half,
  `<C-w>w` / `<C-w>j` / `<C-w>k` (new keymap `focus_detail_split`) move
  between the halves; new option `detail_split` (default true).
- Git signs in the sign column, like gitsigns (`:help gg-ui-git-signs`),
  on by default: every file in a repository shows its unstaged changes
  (added, changed, removed lines; they follow the buffer while it is
  edited) and, dimmer, its staged ones until they are committed; an
  untracked file shows every line, an ignored one nothing. The git
  directory is watched, so staging or committing anywhere updates them.
  New option `signs` (`enabled`, `staged`, `untracked`, `max_lines`,
  `priority`, `text` for the unstaged signs, `staged_text`), highlight groups `GitlabGitSign*` and
  `GitlabGitSignStaged*`, and `gg.git.status.ignored`.
- Comparing any two refs (`:help gg-ui-git-compare`): `m` in the log
  marks a commit, `m` on another shows the diff of the two; `D` in the
  branches view compares the row with a branch or tag picked from a
  list. New keymaps `git_mark`, `git_compare_with` and highlight group
  `GitlabGitMarked`.
- Comparing a branch (`:help gg-ui-git-compare`): `d` on a branch or tag
  in the branches view shows what it has since its merge base with the
  current branch (new keymap `git_compare`). A diff of several commits
  (this, or commits selected in the log / status) has a Commits pane
  below the files: `<CR>` narrows the diff to one commit, `[c` / `]c`
  step through them.
- Stash control in the git status: `Z` stashes the file under the
  cursor, the selected files (visual mode) or a section (the untracked
  files; the unstaged changes, the staged ones staying; the staged
  changes), with a message. On a stash, `n` makes a branch from it and
  `r` renames it. New `gg.git.stash.branch`, `gg.git.stash.rename` and
  `staged` for `gg.git.stash.push`.
- Branch housekeeping in the branches view: local branches are marked
  `default`, `merged` (into the default branch) and, with a GitLab
  project, `!12 merged`; `X` deletes the merged, MR-merged and gone
  branches after one confirm that lists them; `f` fetches with
  `--prune`. `:GG fetch --prune` and the option `git.fetch_prune` prune
  elsewhere. New keymap `git_cleanup`, `gg.git.refs.default`, and
  `merged` for `gg.git.refs.list`.
- A file's history (`:help gg-ui-git-history`): `:GG log %` (or a path)
  and `l` in blame open the log of one file, followed across renames.
  `<CR>` on a commit shows only the file's diff, and `[c` / `]c` there
  step to its change before / after (new keymaps `git_history_older`,
  `git_history_newer`). `gg.git.log.list` takes `follow` and then sets
  each commit's `path` and `old_path`.
- Comparing commits (`:help gg-ui-git-compare`): select commits in visual
  mode in the git log or among the status's recent commits and press
  `<CR>`: the diff viewer shows them as one diff, from the bottom commit's
  parent to the top commit (commits not on one line of history are
  compared directly). New `gg.git.log.is_ancestor`.
- Resolving conflicts in the diff viewer (`:help gg-ui-git-resolve`,
  `docs/git_resolve_design_spec.md`): `<CR>` on a conflict in the git
  status, or `:GG resolve [path]`, shows each file in conflict in the
  viewer's new merge layout: ours and theirs side by side on top, kept
  level with the file's own buffer below. `co` / `ct` / `cb` / `cB` /
  `c0` / `cm` take ours, theirs, both, neither or the base for the
  conflict under the cursor (`<CR>` in a side box takes that side), `]h`
  / `[h` move between conflicts, `gs` writes the file and marks it
  resolved, `cO` / `cT` take a whole side (also for a file one side
  deleted), `gR` writes the conflicts again, `gb` shows the base, `gV`
  three columns. New keymaps `merge_*` and highlight groups
  `GitlabMerge*`.
- Conflicts in the git layer (`:help gg-git-conflict`,
  `docs/git_resolve_design_spec.md`): `gg.git.conflict` lists the paths
  in conflict and reads their base, ours and theirs versions, settles a
  path with one side whole (`take`), deletes it (`remove`) or writes its
  conflicts again (`restore`). Commands gg runs that can leave conflicts
  (a rebase, continuing an operation, applying a stash, a pull) ask git
  for the `zdiff3` conflict style (`diff3` before git 2.35), so every
  conflict carries its base.
- The commit graph of the log and of the status's recent commits shows
  the branch against its upstream: the commits not pushed yet branch away
  from the shared history, the commits not pulled yet (`◌`, dashed) come
  down from the top into HEAD. New highlight groups
  `GitlabGitGraphAhead` and `GitlabGitGraphBehind`.
- Operations in progress, whatever they are (`:help gg-git-operation`): a
  rebase, a merge, a cherry-pick or a revert that stopped shows in the git
  status with its own section ("Merging topic into main  3 commits",
  "Cherry-picking onto main  2/3"), and `c` / `s` / `x` continue, skip and
  abort it like a rebase (a merge commits on `c` and has nothing to skip);
  `:GG continue|skip|abort`; `gg.git.operation`: `state`, `continue`,
  `skip`, `abort`.
- Rebasing (`docs/git_rebase_design_spec.md`, `:help gg-ui-git-rebase`):
  - the rebase editor (`r` on a commit in the log and the status's recent
    commits, `o` on a branch in the branches view, `:GG rebase <ref>`,
    `:GG rebase -i <commit>`): one row per commit, newest on top, with its
    action (pick, reword, squash, fixup, drop) and the history the plan
    makes drawn as it changes; `J` / `K` move commits, `u` / `<C-r>` undo
    and redo, `S` starts. Messages are written in the commit popup before
    the rebase starts, so git never opens an editor;
  - the rebase in progress in the git status: a Rebasing section with the
    commits done, the one git stopped at and those to do; `c` continues,
    `s` / `x` on the section skip / abort; `:GG rebase continue|skip|abort`;
  - quick actions on a commit: `F` folds the staged changes into it, `w`
    rewords it, `d` drops it; `gu` and `:GG rebase undo` undo the last
    rebase;
  - `P` on a branch that diverged from its upstream asks to force-push,
    with a lease on the upstream as last fetched;
  - a merge request's actions menu offers `Rebase locally onto <target>`
    (first when it needs a rebase);
  - `gg.git.rebase`: `range`, `start`, `continue`, `skip`, `abort`,
    `state`, `undo_target`, `undo`, `fixup`; `gg.git.commit.create` takes
    `only`; `gg.git.remote.push`'s `force_with_lease` takes a sha;
  - keymaps `git_rebase`, `git_rebase_onto`, `git_fixup`, `git_reword`,
    `git_drop`, `git_rebase_undo` and the editor's `git_rebase_*`;
    highlight groups `GitlabGitRebase*`.
- The git status: `<Tab>` shows or hides a file's diff under its row (as `=`,
  which still works; the `git_inline_diff` default is now `{ "<Tab>", "=" }`),
  also from any line of that diff; on a section's title it folds the section.
- The inline diff is easier to read: a header per hunk with the function it
  is in and a rule, old and new line numbers, tinted added and removed lines
  with the changed characters marked, and `+N −M` on the file's row. File
  rows start with `▸` / `▾`.
- A commit graph in the log and in the status's recent commits: topological
  order, one coloured line per branch, `●` commits, `○` merges, forks and
  joins drawn with box characters (`gg.ui.git.graph`, pure). New highlight
  groups `GitlabGitGraph1` … `GitlabGitGraph6`, `GitlabGitHunkSection`,
  `GitlabGitHunkRule`, and for the commit popup `GitlabCreateCommit`,
  `GitlabCreateCountLong`, `GitlabCreateCountTooLong`.
- The log: `a` (`git_log_all`) shows every branch, remote branch and tag,
  again only the current one; `:GG log --all`.
- `gg.git.log.list` / `list_all`: `graph = true` (topological order; with
  `paths`, parents rewritten to the listed commits).

### Changed

- The review shows its threads beside the code instead of between its lines
  (`:help gg-ui-review-threads`): cards in a box on the right, each level
  with its line and tied to it, with empty rows in the diff where two would
  overlap. Their colour says how a thread stands; resolved ones are folded.
  A narrow window and side by side show a mark on the line and the card of
  the one under the cursor. The keys work from the line of the code too, the
  menu `c` and the hints show only what applies there, and `]c` / `[c` go on
  into the next file. `cl` replaces the list of threads below the files. The
  files pane and the header count the unresolved threads. New highlight
  groups `GitlabThread*`.
- Comments in the review are written in the threads' box, level with the
  code they are about, and in edit mode (`gL`) threads can be answered and
  resolved while the file stays open.
- Diffs are easier to read (the review, `:GG diff`, the diffs in the
  status). The marks inside a changed line are whole words instead of
  single characters. A removed line is compared with the added line most
  like it, not the one at the same position, and sits beside it side by
  side. Added and removed lines have a soft green and red background made
  from the colourscheme, the changed words a stronger one: the groups
  `GitlabDiffAddLine`, `GitlabDiffDeleteLine`, `GitlabDiffAddText` and
  `GitlabDiffDeleteText` no longer link to `DiffAdd`, `DiffDelete` and
  `DiffText` (link them yourself to have those back). Syntax colours come
  from the whole file, so a hunk inside a comment or a string looks like
  one; a review reads the file shown for that, from the local repository
  or once from GitLab.
- A lighter commit graph in the git log and the status: commits are
  small dots (`•`, merges `◦`) in their lane's colour, every line is
  muted (new highlight group `GitlabGitGraphLine`, linked to `NonText`),
  and a lane crossing a merge line passes over it (`◦─│─╮`) instead of
  cutting it with `┼`. The lines of the commits not pushed or not pulled
  keep their colours.
- The git screens' key hints: Push only when there are commits to push
  (ahead of the upstream, or, without one, on no remote branch). Rebasing
  a commit (`r`, `F`, `w`, `d`) is the log's only: the status's recent
  commits no longer offer it (`r` there renames a stash). The log no
  longer hints `y` (still copies the sha) and has no `b`.
- File history: `l` on a file in the status opens it. `a` (every branch)
  and the rebase keys are refused there: with every branch git's
  `--follow` loses commits, so `:GG log --all <file>` shows the file's
  path without following renames. New `not_remotes` for
  `gg.git.log.list`.
- The diff viewer no longer hints `y` (copy the commit's or stash's sha);
  the key still works.

- Blame is a column beside the file, like gitsigns: a split on the left of
  the file's window, scroll- and cursor-bound to it, each run of a commit
  bracketed in its colour (commit, author, date, then the subject); the
  run under the cursor is highlighted on both sides, and the blame follows
  unsaved edits and writes. `:GG blame` toggles it; `B` in the status
  edits the file with it. New highlight groups `GitlabBlame*`.
- The git status' hints: fetch always, pull only with commits to pull,
  push only with commits to push (or a branch never pushed), nothing about
  pushing during an operation; edit and blame on files, stash on the file
  sections, `V` to compare on the recent commits. The log does not offer
  rebasing on commits not pulled yet.
- The git status header has labelled rows (`Head`, `Upstream`, `GitLab`),
  each with its state right-aligned.
- Boxes touch: no empty row under a header and no empty column beside a
  sidebar, so the buffer behind no longer shows through between them.
- Committing (`c` / `C` in the git status, `:GG commit`) happens in a popup in
  the design of the creation popups instead of a composer docked under the
  status: the one-line commit message on top with its length (a warning past
  50 characters, an error past 72) and below it the staged files with their
  stats and diffs. There is no body; an amend starts from the commit's
  subject, keeps its body and also shows what the commit already holds.
  `<Tab>` goes between the two, `<C-s>` commits, `<Esc><Esc>` cancels. The
  creation popup can now have a read-only pane, beside or instead of the
  body.
- The recent commits in the git status fill the window (at least 10).
- The commit graph draws a tee (`┬` / `┴`) where its horizontal line goes on
  past a lane that branches or joins, instead of a corner (`○─┬─╯`, not
  `○─╮─╯`).
- The key hints of the git status, log and branches follow the cursor: only
  the keys that do something on the row under it (no stage / unstage on a
  commit, no rename on a tag). The log's cursor starts on the first commit.

### Fixed

- A comment being written is no longer thrown away by leaving its window or
  by `<Esc>`: the window can be left and entered again, `<Esc>` asks, and
  keys that would close it lead back to it first.
- `gC` in the review commits the files changed in edit mode, all of them and
  only those: it took along changes in files that were only looked at, and
  forgot files edited before a reload. It asks when something else is staged.
- A key of two steps that starts with `g`, `z`, `[` or `]` set for an action
  of a menu no longer takes that key away from Vim.
- `:Gitlab group/project` opened from the repository of another project no
  longer takes that repository's branch for a new merge request or pipeline,
  nor pushes from it: it uses the project's own clone, or says that there is
  none. From a git screen (`:GG`) the merge request's local actions use that
  screen's repository, wherever Neovim was started.
- A file opened while a screen has the focus (`:edit`, `:buffer`, `gf`,
  `<C-o>`) no longer ends up inside the screen's boxes: the screens close
  and it opens in the window under them, with that window's own options
  (line numbers, signs). Over the log in a window, `<C-o>` then goes back
  to the log.
- Editing in the diff (`gL`) and the merge layout work again on Neovim's
  development version, which removed the event `BufModifiedSet`
  (`OptionSet` is used there).
- Git and curl no longer fail to start on Neovim 0.10: the runner and the
  curl backend passed `true` for a collected output, which `vim.system`
  accepts only from 0.11.

## 2.0.0 (unreleased: merged, not tagged yet)

gg becomes a git and GitLab client. See [docs/v2/MIGRATION.md](docs/v2/MIGRATION.md)
for what changes for existing users.

### Breaking

- The GitLab API moved from `require("gg")` to `require("gg.gitlab")`
  (resources, `config`, `context`, `testing`, the diff positions). There is no
  compatibility shim. `require("gg")` keeps `setup`, `version`, `task`,
  `errors` and `diff`.
- One `setup` for every layer: `require("gg").setup({ gitlab = { ... }, git =
  { ... }, log = { ... } })`. gg 1.x top-level keys (`hosts`, `timeout`,
  `retry`, `curl`, `transport`) are a validation error that names their new
  place.

### Added

- `gg.git`, the local git layer: `repo`, `status`, `diff`, `log`, `refs`,
  `stage` (files, hunks and single lines), `commit`, `remote`, `stash`,
  `blame`, `show`, plus `run` / `stream` for any other command. Async, never
  prompts, parses machine formats only, git 2.30+. Error kinds `git`,
  `not_a_repo` and `conflict`.
- `gg.diff` (shared, pure): unified diff parsing and splitting.
- `:GG`: the status of the local repository (stage, unstage and discard by
  file, hunk or line; commit and amend in a composer; stash; fetch, pull,
  push), the log, the branches (switch, create, rename, delete, upstream),
  blame, and the diff viewer on unstaged or staged changes, a commit, a stash
  or two revisions. Subcommands open a screen or run an action directly.
- GitLab from the git screens: the current branch's merge request and
  pipeline in the status header (`gm`, `gp`, `gx`), a merge request offered
  after a branch's first push, the merge request of a commit in the log and
  blame (`gm`, `gx`), each commit's pipeline in the log (opt-in,
  `git.log_pipelines`).
- Merge requests: "Check out locally" in the actions menu (the source
  branch, or `mr-<iid>` for a fork). The review reads files from the local
  repository when it has the commit.
- `gg.gitlab.merge_requests.for_commit` / `for_commit_all`: the merge
  requests that contain a commit.
- `gg.git.remote.fetch` takes `refspecs`.
- `gg.ui.diff`: the review's diff viewer as a component any source can
  drive (the review is now its GitLab source, the git screens its git
  source).
- `:checkhealth gg` reports git next to GitLab.

### Fixed

- The pipeline creation popup kept a deleted variable line's type mark on
  the next line.
