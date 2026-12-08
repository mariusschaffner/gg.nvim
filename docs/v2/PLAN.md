# gg.nvim v2.0 plan

gg.nvim becomes one plugin that is both a **git client** and a **GitLab client**.
All work happens on the branch `v2.0` and is merged to `master` once, at the end
(Phase 6).

This file is the working checklist. Tick items as they land. All decisions below
were confirmed on 2026-12-07.

---

## Ground rules

- Every phase ends with `make test` green. Commits within a phase may be small,
  but none may leave the suite red.
- Phases 1 and 2 are **refactors only**: no behavior change visible to a user.
  Any behavior change found to be necessary is a separate, named commit.
- Moves are done with `git mv` in their own commit (no content edits in the same
  commit) so history and blame follow the files.
- The fixed decisions in `CLAUDE.md` stay: Neovim >= 0.10, built-in APIs only,
  curl via `vim.system`, no runtime dependencies, async Tasks, mini.test, LuaLS
  annotations on every public function and model.
- `CLAUDE.md` is updated in the same commit as the change that makes it
  outdated, never later.

---

## Target architecture

```
lua/gg/
  init.lua          umbrella: setup(), version; re-exports nothing else
  health.lua        :checkhealth gg, one section per layer
  core/             shared: task, errors, log, redact
  diff.lua          unified diff parser + DiffFile/DiffHunk models (pure)
  gitlab/           the GitLab API layer (today's gg.*)
    init.lua        facade: the only stable surface of the GitLab layer
    config.lua      hosts, tokens, limits, backend
    context/ transport/ graphql/ rest/ models/ resources/
  git/              the local git layer (new)
    init.lua        facade: the only stable surface of the git layer
    runner.lua      vim.system wrapper -> Task
    parse/          pure parsers of git output
    models/         pure domain objects
    resources/      repo, status, diff, log, refs, ...
  ui/
    lib/ components/
    diff/           generic diff viewer (new, from ui/detail/review)
    issues/ merge_requests/ pipelines/ create/ detail/   (GitLab screens)
    git/            local screens: status, log, branches, commit (new)
plugin/gg.lua       user commands
```

### Dependency rules

```
gg.ui.*          -> gg, gg.gitlab, gg.git, gg.diff     (facades only) + gg.ui.*
gg.gitlab.*      -> gg.core, gg.diff                    never gg.git
gg.git.*         -> gg.core, gg.diff                    never gg.gitlab
gg.core, gg.diff -> nothing
gg (init)        -> gg.gitlab.config, gg.git.config     (setup only)
```

- `gg.gitlab` never runs `git`. `gg.git` never talks HTTP.
- Anything that needs both (check out a merge request, find the MR of HEAD)
  lives in `gg.ui` (or a later `gg.workflows` above both layers, if the UI
  is not the right place; decide when the first such case appears).
- `gg.ui.diff` requires only `gg.diff`, `gg.ui.lib`, `gg.ui.components` and
  `gg.ui.highlights`. It knows nothing about GitLab or git.
- `tests/unit/test_architecture.lua` enforces all of the above.

---

## Decisions

| # | Decision | Status |
|---|----------|--------|
| D1 | Namespace: GitLab layer moves to `gg.gitlab`, git layer is `gg.git`, shared `gg.core` and `gg.diff`. | agreed |
| D2 | Config: one call, `require("gg").setup({ gitlab = { hosts = ... }, git = { ... } })`. `gg.ui` keeps its own `setup()`. | agreed |
| D3 | Compatibility: clean break, no shim re-exporting `gg.gitlab` from `gg`. Old top-level config keys (`hosts`, ...) produce a clear validation error that names the new key. | agreed |
| D4 | Error kinds: shared list stays; git adds `git` (non-zero exit, with stderr in `details`), `not_a_repo`, `conflict`, `not_found` reused for missing refs/paths. `CLAUDE.md` lists shared + per-layer kinds. | agreed |
| D5 | Minimum git version: 2.30 (porcelain v2 status, `--format` features used by the parsers). Checked in `:checkhealth gg`, not at runtime on every call. | agreed |
| D6 | git tests: pure parser tests against recorded output in `tests/fixtures/git/`, plus integration tests that create throwaway repos in a temp dir. Real `git` is required to run the suite (no network). | agreed |
| D7 | User command: `:GG [subcommand]` (`:GG` = status of the current repo, `:GG gitlab [project]` = today's picker). `:Gitlab` stays as an alias for the picker. `:Git` is not used (fugitive). | agreed |
| D8 | Version: tag `v2.0.0` on `master` after the merge. Do not create a tag named `v2.0`, so the name stays unambiguous with the branch. | agreed |

---

## Phase 0 — Preparation

- [x] Create branch `v2.0` from `master` and push it.
- [x] Commit this plan as `docs/v2/PLAN.md`.
- [x] Record the baseline: `make test` count and timing on `master`.
- [x] Get D2–D8 answered (at least D2, D3 before Phase 1; D4–D6 before Phase 3; D7 before Phase 4).

---

## Phase 1 — Namespace split (`gg.gitlab`, `gg.core`, `gg.diff`)

Rename only. Callers see `require("gg.gitlab").issues` instead of `require("gg").issues`.

**Moves** (one `git mv` commit, then one commit that fixes requires):
- [x] `lua/gg/{config.lua,context,transport,graphql,rest,models,resources}` -> `lua/gg/gitlab/...`
- [x] `lua/gg/init.lua` (current facade) -> `lua/gg/gitlab/init.lua`
- [x] `lua/gg/models/diff.lua` -> `lua/gg/diff.lua` (the parser and its types are
      not GitLab-specific). `models/position.lua` stays in `gg.gitlab` (GitLab
      comment positions).
- [x] `lua/gg/core` stays where it is.
- [x] `graphql/queries/*.graphql`: update any path lookups that resolve query
      files relative to the module.

**Facades and config:**
- [x] New `lua/gg/init.lua`: `setup(opts)`, splitting `opts.gitlab` / `opts.git`
      to each layer's config; `version`. Nothing else (D3).
- [x] `gg.gitlab.config`: the current config, unchanged schema, now reached as
      `opts.gitlab`. Validation error for old top-level keys (D3).
- [x] `gg.gitlab` facade exposes `diff = { parse = gg.diff.parse, line_position, ... }`
      as today, so GitLab callers keep one entry point for positions.
- [x] `health.lua`: section "gitlab" (current checks); section "git" added in Phase 3.

**Consumers:**
- [x] `gg.ui.*`: `require("gg")` -> `require("gg.gitlab")` (about 28 files); `ui/project.lua`
      error messages that mention `require("gg").setup({ hosts = ... })` updated
      to the new shape.
- [x] `plugin/gg.lua` unchanged in behavior.

**Tests and docs:**
- [x] Move `tests/unit/{context,graphql,models,resources,rest,transport}` ->
      `tests/unit/gitlab/...`; `test_diff.lua` -> `tests/unit/test_diff.lua`.
      Fixtures stay at `tests/fixtures/{rest,graphql,transport}` (paths are
      data, not modules; moving them buys nothing).
- [x] `tests/helpers.lua`, `tests/support/*`: update requires.
- [x] `test_architecture.lua`: new layer table (`gg.core`=0, `gg.diff`=pure,
      `gg.gitlab.*` layers as today under the prefix, `gg.git.*` reserved,
      `gg.ui` above facades; the two client layers may not require each other).
- [x] `test_public_api.lua`, `test_docs.lua`: walk `require("gg.gitlab")`
      instead of `require("gg")`; add a check that `require("gg")` exposes only
      `setup` and `version`.
- [x] `doc/gg.txt`: restructure into `gg` (setup), `gg-gitlab` (API), `gg-ui`;
      `test_docs` keeps the help file complete.
- [x] `README.md`: new setup snippet, new requires.
- [x] `CLAUDE.md`: description, architecture tree, dependency rules, config shape.

**Exit:** `make test` green; `:Gitlab` works exactly as before with the new config shape.

---

## Phase 2 — Generic diff viewer (`gg.ui.diff`)

Pull the source-independent part of the merge request review out of
`ui/detail/review/` so that both GitLab and git can drive it. The review must
behave identically afterwards.

### Interface

The viewer is fed by a **source** (an adapter) and decorated by optional
**annotations**. Everything it needs comes through these; it never fetches
anything itself.

```lua
---@class gg.ui.diff.Source
---@field id string                      stable key, e.g. "gitlab:host/project!12@<head sha>" or "git:<root>:index"
---@field title fun(): string            header text
---@field files fun(): gg.Task<gg.ui.diff.File[]>         file list with status, paths, counts
---@field hunks fun(file): gg.Task<gg.DiffHunk[]|nil, string|nil>  diff of one file (or why there is none)
---@field content? fun(file, side: "old"|"new"): gg.Task<string[]> full file text, for expanding gaps
---@field syntax? fun(file): string|nil  filetype for highlighting
---@field viewed? boolean                whether "viewed" marks are kept (stored per `id`)

---@class gg.ui.diff.Annotations
---@field rows fun(file, line_meta): gg.ui.Doc|nil   extra rows drawn under a diff line (threads, blame, ...)
---@field signs? fun(file, line_meta): string|nil    sign column text
---@field refresh_event? string                       redraw when the owner says so

---@class gg.ui.diff.Action
---@field key string
---@field desc string                    shown as "[<key>] <desc>"
---@field run fun(view, ctx)             ctx: file, current line meta, selection range
```

`gg.ui.diff.open(stack, { source, annotations?, actions?, side_panes? })` pushes
the viewer on the screen stack.

### Moves and splits

| From `ui/detail/review/` | To | Notes |
|---|---|---|
| `model.lua` | `ui/diff/model.lua` | drop `require("gg")`; uses `gg.diff` types only |
| `intraline.lua` | `ui/diff/intraline.lua` | as is |
| `files.lua` | `ui/diff/files.lua` | file tree |
| `viewed.lua` | `ui/diff/viewed.lua` | key becomes `source.id`; migrate the existing JSON keys (MR + head sha) on first read |
| `render.lua` | `ui/diff/render.lua` | thread boxes removed; calls `annotations.rows` instead of `activity.render` |
| `view.lua` (generic half) | `ui/diff/view.lua` | load/show/step_file/pick_file/jump/fold/toggle_all/viewed/split/switch_side/syntax/panes/header chrome |
| `view.lua` (GitLab half) | `ui/detail/review/view.lua` | source adapter, comment/reply/edit/delete/resolve/submit, threads pane, pending drafts |
| `threads.lua`, `thread_list.lua`, `position.lua`, `submit.lua` | stay | GitLab-specific |
| — | `ui/detail/review/source.lua` | new: `gg.ui.diff.Source` backed by `mr_changes.diffs_all` + `files.raw` |
| — | `ui/detail/review/annotations.lua` | new: threads and drafts as `rows`, using `activity.render` |

### Steps

- [x] Write the interface types in `ui/diff/init.lua` and the architecture rule for `ui/diff`.
- [x] Move the pure modules (`model`, `intraline`, `files`, `viewed`) with
      their tests (`test_review.lua` split into `tests/unit/ui/diff/*` and
      `tests/unit/ui/test_review.lua`).
- [x] Make `render` take annotations; keep a test that renders the same rows as
      before for an MR with threads (golden output from the current code,
      captured before the change).
- [x] Split `view.lua`: generic controller first with the GitLab view calling
      into it, then move GitLab-only methods out. Keymaps: generic ones in the
      viewer, GitLab ones registered as `actions`.
- [x] `viewed.lua` key: the review keeps its 1.x key format
      (`host/project!iid@head`) and the store keeps its file name, so no
      migration is needed; the viewer stores marks under any key a source
      gives it (tested with a static source).
- [x] Update `CLAUDE.md` "UI layer" section (review description, `ui/diff`
      purity list: everything except `view.lua` is pure).

**Exit:** `make test` green; manual check of the MR review: unified + split,
fold/expand gaps, jump between changes/threads, comment, reply, edit, delete,
resolve, viewed marks survive, submit with approve.

---

## Phase 3 — git layer (`gg.git`)

Same conventions as `gg.gitlab`: Tasks, normalized errors, models, no blocking,
LuaLS types, facade-only access from the UI.

### Runner

- [x] `runner.lua`: `run(root, args, opts) -> Task<{ stdout, stderr, code }>`
      via `vim.system`, cancellable (kills the process). Always passes
      `--no-pager`, `-c core.quotepath=false`, `-c color.ui=never`; env
      `GIT_TERMINAL_PROMPT=0`, `LC_ALL=C`, `GIT_OPTIONAL_LOCKS=0` for reads.
- [x] Streaming variant for large output (log, blame of big files) that feeds
      lines to a callback instead of buffering.
- [x] Error mapping (D4): exit code + stderr -> `git` / `not_a_repo` /
      `conflict` / `not_found`; stderr redacted (URLs with credentials).
- [x] Commands that need credentials (push, pull, fetch) never prompt; an auth
      failure maps to `auth` with a hint to configure a credential helper.

### Parsers (pure, `git/parse/`) and models

- [x] status: `status --porcelain=v2 -z --branch` -> branch, upstream,
      ahead/behind, entries (staged/unstaged/untracked/conflicted, renames).
- [x] log: `log -z --format=<fields separated by %x1f>` -> commits (sha,
      parents, author, dates, refs, subject, body).
- [x] refs: `for-each-ref --format=...` -> branches, remote branches, tags, upstreams.
- [x] diff: reuse `gg.diff.parse` (`--no-color --no-ext-diff -U3`); add a
      multi-file splitter for `git diff` output.
- [x] blame: `blame --porcelain` -> line -> commit.
- [x] stash: `stash list -z --format=...`.
- [x] Recorded outputs in `tests/fixtures/git/<command>/<name>.txt`.

### Resources (`gg.git.*`)

- [x] `repo`: `root(path)`, `git_dir`, `head`, `remotes`, `remote_url(name)`.
- [x] `status`
- [x] `diff`: worktree vs index, index vs HEAD, between two revs, one file.
- [x] `log`: single page (`skip` + `limit`) and iterator with a required limit,
      same pagination rule as the GitLab layer.
- [x] `refs`: list, current branch, create, delete, rename, checkout/switch.
- [x] `stage`: add/remove paths; stage/unstage/discard **hunks and lines**
      through `apply --cached` (and `apply -R`) with a patch built from
      `gg.diff` hunks.
- [x] `commit`: create, amend, with message from a buffer (`-F -` via stdin).
- [x] `remote`: fetch, pull (ff-only by default), push (with `-u`), progress
      reported through a callback.
- [x] `stash`: list, push, apply, pop, drop.
- [x] `blame`
- [x] `show`: file content at a rev (for diff gap expansion).

### Wiring

- [x] `gg.git` facade + `gg.git.config` (D2: e.g. `git = { binary = "git", timeout = ... }`).
- [x] `ui/project.lua`: replace its own `vim.system` calls with `gg.git.repo` /
      `gg.git.refs` / `gg.git.remote`; it stops being the exception in `CLAUDE.md`.
- [x] `:checkhealth gg`: git section (binary, version >= D5, inside a repo?).
- [x] Tests (D6): parser tests on fixtures; integration tests in temp repos
      (init, commit, branch, stage hunk, conflict, stash), each test creating
      and removing its own repo; architecture test: only `gg.git.runner`
      calls `vim.system`, nothing outside `gg.git` runs `git`.
- [x] `doc/gg.txt` `gg-git` section; `CLAUDE.md` git layer conventions.

**Exit:** `make test` green; `gg.ui.project` uses `gg.git`; no other module runs git.

Notes from the implementation: the config keys are `cmd`, `timeout` and
`remote_timeout` (seconds, 0 = no limit); commit and switch run hooks and
use `remote_timeout`. Hunk and line staging is one call,
`stage.hunks(root, section, parts, action)`, over the pure `gg.git.patch`.
`log.list_all` streams through `runner.stream`; blame is buffered (one file).
Added beyond the list: `refs.set_upstream`, `remote.delete_branch`,
`stage.intent` (`add -N`), `gg.git.run`/`stream` for any other command.
Local writes are queued per repository so rapid staging never hits
`index.lock`.

---

## Phase 4 — Local git UI (`gg.ui.git`)

Screens use the existing components (stack, layout, float, select, list,
tabs, hints, highlight groups with `default = true`).

- [x] **Diff source for git** (`ui/git/source.lua`): a `gg.ui.diff.Spec` over
      `gg.git.diff` + `gg.git.show` for the worktree (untracked files shown
      whole), the index, a commit, a stash and two revisions. (No ids: the
      git source keeps no viewed marks, `viewed = false`.)
- [x] **Status view** (`:GG`): head/upstream/ahead-behind header; sections
      conflicts, untracked, unstaged, staged, stashes, recent commits;
      `[s]` stage, `[u]` unstage, `[x]` discard (with confirm), `[<CR>]` open
      the diff viewer on the file, `[=]` inline diff (`s`/`u`/`x` on its
      hunks and visual lines too); refresh on `BufWritePost` and
      `FocusGained` (debounced; not while covered: it reloads whenever it is
      on top again).
- [x] **Hunk/line staging in the diff viewer**: actions on the git source
      (`[s]`/`[x]` on unstaged, `[u]` on staged; a hunk or a visual selection).
- [x] **Commit composer**: `components/composer` docked in the status,
      `filetype=gitcommit`, opens the staged diffs; commit, amend (seeded with
      HEAD's message); cancel is the composers' `cancel_edit` (`<Esc>`), not
      `<C-c>`, like every other composer.
- [x] **Log view**: paginated list (100, `P` more; no graph);
      `[<CR>]` commit -> diff viewer (`gg.git.diff.commit`: against the first
      parent, root commits included); `[y]` copies the sha.
- [x] **Branches**: a screen of its own (Local/Remote/Tags sections) rather
      than a bare `select`, with switch, create, delete (force on a second
      ask), rename, set upstream (chosen in `select`), log of a branch.
- [x] **Remote**: fetch / pull / push with progress (echoed, throttled) and a
      notice; push sets upstream (`-u origin`) when there is none.
- [x] **Stash**: list (status section), apply, pop, drop, show (diff viewer).
- [x] **Blame**: blame screen for the current buffer (unsaved text counts as
      not committed); `[<CR>]` opens the commit.
- [x] `plugin/gg.lua`: `:GG` with subcommands + completion (D7); `:Gitlab`
      stays; `:GG gitlab [project]` is the same picker.
- [x] Tests: pure parts (status model, sections, render, log/branches/blame
      render, source specs) headless; views tested with temp repos
      (`tests/unit/ui/test_git_render.lua`, `test_git_views.lua`).
- [x] Design specs in `docs/` for status, log and commit screens
      (`git_status_design_spec.md`, `git_log_design_spec.md`,
      `git_commit_design_spec.md`).

**Exit:** `make test` green; daily workflow (stage, commit, push, branch,
stash, log) possible without leaving gg.

---

## Phase 5 — git x GitLab workflows

Each item lives in `gg.ui` and uses both facades.

- [x] Status view header: merge request and pipeline status of the current
      branch (`[m]` open the MR detail, `[p]` the pipeline).
      *Done as `gm` / `gp` (`m` and `p` alone are taken: `p` is pull), `gx`
      the MR in the browser; `gm` without an MR opens the creation popup.
      The project is the first remote (origin first) on a configured host
      (`ui/git/gitlab.lua`); asked again on branch/HEAD change, after a
      push, after an MR/pipeline change above, else at most every 60 s.*
- [x] Push -> "create merge request?" (reuses the creation popup); the
      creation popups' own branch/push handling switches to `gg.git`.
      *Asked after the first push of a branch (no upstream before) that is
      not the default branch and has no open MR; `git.offer_merge_request`
      turns it off. The popups already pushed through `gg.git`
      (`ui/project.lua`).*
- [x] Check out a merge request locally from its detail view (fetch the
      source branch, including from forks).
      *In the `A` menu of an open MR. Same project: `+refs/heads/<b>:
      refs/remotes/<remote>/<b>`, then switch (a new branch tracks it).
      Fork: `refs/merge-requests/<iid>/head:refs/heads/mr-<iid>` (no `+`: a
      branch that would not fast-forward is left alone). Needed the
      additive `refspecs` option of `gg.git.remote.fetch`.*
- [x] Review locally: open the MR review with unchanged lines from the
      working tree when HEAD matches the MR head SHA.
      *Done from local objects instead of the working tree: when the
      working directory's repository has the commit (`git show <sha>:path`),
      for any HEAD; else GitLab as before. The working tree could hold
      uncommitted edits that are not the MR's.*
- [x] Blame / log -> merge request of a commit (`[o]` open in gg, `[O]` in the browser).
      *Done as `gm` / `gx`, the same keys as in the status (`o` is
      open_file elsewhere). New resource `gg.gitlab.merge_requests.for_commit`
      (+ `_all`; REST, fixture recorded from gitlab.com).*
- [x] Log view: pipeline status per commit (opt-in; batched GraphQL query).
      *`require("gg.ui").setup({ git = { log_pipelines = true } })`: one
      `pipelines.list` of the last 100 (the branch's for a log of HEAD, else
      the project's), matched by sha.*

**Exit:** `make test` green; each workflow covered by a test with the fake
backend + a temp repo.

---

## Phase 6 — Release

- [x] `README.md`: positioning (git + GitLab client), setup, screenshots.
      *Positioning, setup, the git layer, `:GG` and the GitLab workflows are
      in. No screenshots: they need captures of a real Neovim session; the
      design mockups under `docs/` are not screenshots.*
- [x] `doc/gg.txt` complete (`test_docs` green).
- [x] `docs/v2/MIGRATION.md`: config shape (D2), `require("gg")` ->
      `require("gg.gitlab")` (D3), new command (D7).
      *Also the new error kinds, the health sections and the UI options.*
- [x] `CHANGELOG.md` entry for 2.0.0. *Marked unreleased until the merge.*
- [x] `CLAUDE.md` final pass against the code.
- [ ] Merge `v2.0` into `master` (merge commit, no squash, to keep the phase
      history); tag `v2.0.0` (D8).
      *Not done: the merge was not approved. Everything is on `v2.0`,
      waiting for review.*

---

## Notes

- Baseline (Phase 0, Neovim 0.11.5): 840 cases, one failing on `master`
  (`test_create_pipeline`: a deleted line's variable type moved to the next
  line); fixed first.
- Order inside a phase may change; the phase order should not: Phase 2 needs
  Phase 1's `gg.diff`, Phase 4 needs Phases 2 and 3, Phase 5 needs Phase 4.
