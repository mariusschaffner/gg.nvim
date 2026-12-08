# Changelog

## 2.0.0 (unreleased: on the `v2.0` branch, not merged or tagged yet)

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
