# Resolving conflicts — UI spec

A merge, rebase, cherry-pick, revert or stash that stops on a conflict
leaves files in the working tree with conflict markers, and three versions
of each in the index: the base (stage 1), ours (stage 2) and theirs
(stage 3). gg resolves them in the diff viewer: a conflicted file is shown
in a third layout of the viewer, **merge**, beside its unified and side by
side layouts. The two sides are on top, the file itself below, and one key
takes a side for a conflict.

Shared foundation: `docs/detail_views_design_spec.md`, the diff viewer
(`gg.ui.diff`), the operation in progress (`gg.git.operation`).

## Words

- **Ours / theirs:** git's stage 2 and stage 3. The UI never says "ours"
  or "theirs" alone; it names each side (see "Sides").
- **Base:** stage 1, the common ancestor. Missing when both sides added
  the file (add/add).
- **Region:** one conflict in the file: the lines between `<<<<<<<` and
  `>>>>>>>`. It has an ours part, a base part (when the markers carry one)
  and a theirs part.
- **Result:** the file in the working tree: what gets written and staged.
- **Resolved file:** a file that is no longer unmerged in the index (it was
  staged, taken whole, or removed).

## Sides

The two sides are named from the operation in progress:

| Operation | Ours | Theirs |
|---|---|---|
| merge | the current branch (`main`) | what is merged (`topic`, else the short SHA) |
| rebase | what it rebases onto (`main`, else `onto 1a2b3c4`) | the commit being replayed (`1a2b3c4 Add the parser`) |
| cherry-pick | the current branch | the commit picked (`1a2b3c4 Add the parser`) |
| revert | the current branch | `revert of 1a2b3c4` |
| none (a stash applied with conflicts) | `HEAD` | `incoming` |

A box title carries the name, then the git word, muted: `main · ours`.

## Conflict style

The markers are what the merge layout works from, so gg asks git for the
most informative style when it runs a command that can leave conflicts
(`merge`, `rebase`, `cherry-pick`, `revert`, `stash apply|pop`, `pull`,
`checkout -m`): `-c merge.conflictStyle=zdiff3` (git ≥ 2.35), else
`diff3`. Both carry the base part (`|||||||`) of each region; zdiff3 also
moves lines both sides share out of the region, so regions are smaller.

Files whose markers have no base part (a conflict left by git run outside
gg with the default style) still work: `cm` (take the base) is refused for
such a region with `No base in the markers · [gR] writes the conflict again
with it`.

## The merge layout

A file with status `U` (unmerged) opens in the merge layout when the
source can give its versions (`spec.merge`). The diff viewer's boxes:

| Box | unified | side by side (`gV`) | merge |
|---|---|---|---|
| `content` | the diff | the old side | **ours** (read-only) |
| `right` | — | the new side | **theirs** (read-only) |
| `result` | — | — | **the file's own buffer** |

```
╭ git › resolve ────────────────────────────────── Merging topic into main ╮
 src/parser.lua · 2 of 3 conflicts left · 1 of 4 files resolved
╰──────────────────────────────────────────────────────────────────────────╯
╭ Conflicts 4 ─╮╭ main · ours ───────────────────╮╭ topic · theirs ────────────────╮
 ✗ parser.lua 2   12   local x = parse(a)           12   local x = parse(a, opts)
 ✗ util.lua   1   13 ▌ return x                     13 ▌ if not x then
 ● README.md      ┄┄                                14 ▌   return {}
 ✓ Makefile       ┄┄                                15 ▌ end
                ╰───────────────────────────────╯╰───────────────────────────────╯
                ╭ Result · src/parser.lua [+] ──────────────────── conflict 1/3 ╮
                  local x = parse(a)
                  <<<<<<< main                   [co] main [ct] topic [cb] both
                  return x
                  ||||||| base
                  return y
                  =======
                  if not x then
                    return {}
                  end
                  >>>>>>> topic
                ╰─ [co] ours [ct] theirs [cb] both [gs] stage ── [gV] columns ╯
```

- **Default:** stacked, ours and theirs side by side on top, the result
  below, the files pane on the left. The result box takes 55% of the
  height (at least 8 lines).
- **`gV`:** three columns, ours | result | theirs, with the files pane
  hidden for the room; `gV` again goes back.
- **`gb`:** a base box (stage 1, read-only) between ours and theirs, or
  hidden again. Refused without a base (`No common ancestor: both sides
  added the file`).

### Ours and theirs

- The whole stage, rendered by the viewer (read-only, syntax colours,
  line numbers in the gutter).
- Lines the side changed against the base: `GitlabMergeOurs` /
  `GitlabMergeTheirs` in the gutter (`▌`) and line background; words that
  changed within a line through `intraline`.
- The lines of the region under the cursor in the result: a stronger
  background (`GitlabMergeCurrent`).
- **Alignment:** each side is kept level with the result. Filler rows
  (`┄┄`, `GitlabMergeFiller`) are real rows of the side's doc; the result
  gets `virt_lines` only where a side is longer than the result's region.
  The line maps come from `vim.diff` (indices) between the stage and the
  result as that side would make it (every region taken as that side).
- The cursors follow each other through the line maps (`_follow`);
  `<Tab>` cycles ours → theirs → result.

### The result

- The file's own buffer (`bufadd` + `bufload`): `:w`, undo, the LSP and
  the user's mappings work as in any buffer. The viewer adds its keys
  buffer-locally and removes them, its autocommands and its extmarks when
  the screen closes; the buffer stays loaded.
- Regions are parsed from the buffer on open and again on `TextChanged` /
  `TextChangedI` (debounced, 150 ms). Each region is tracked with an
  extmark over its lines and remembers its original parts, so a region
  already resolved can be picked again.
- Decorations (extmarks, never text): the marker lines in
  `GitlabMergeMarker` with the side's name as virtual text at the end of
  the `<<<<<<<` line and the region's keys; the ours part in
  `GitlabMergeOurs`, the base part in `GitlabMergeBase`, the theirs part in
  `GitlabMergeTheirs`; a resolved region gets `GitlabMergeResolved` in the
  sign column.
- The title: `Result · <path>`, `[+]` when modified; on the right:
  `conflict 2/3` under the cursor, else `3 conflicts`, or `resolved` once
  no markers are left.

## Keys

In the result and in the side boxes (side boxes: for the region the line
belongs to):

| Key | Action |
|---|---|
| `]h` / `[h` | next / previous region (the same keys as hunks in the other layouts) |
| `co` | take ours for the region |
| `ct` | take theirs |
| `cb` | take both: ours, then theirs |
| `cB` | take both: theirs, then ours |
| `c0` | take none (delete the region) |
| `cm` | take the base |
| `<CR>` (side box) | take that side for the region |
| `cO` / `cT` | the whole file as ours / theirs (confirm; `checkout --ours/--theirs`, then staged) |
| `gs` | write the result and stage it; asks first when markers are left (`2 conflict markers are left in src/parser.lua · stage anyway?`). Then the next unresolved file. |
| `gR` | recreate the conflict (`checkout -m`, in the style above); confirm: `Discard your changes to src/parser.lua and recreate its conflicts?` |
| `gb` | show / hide the base box |
| `gV` | stacked / three columns |
| `]f` / `[f` / `gf` | next / previous / pick a file |
| `q` / `Q` | back / close all; an unsaved result asks first (write, discard, cancel) |

Taking a side edits the buffer (one undo step); nothing is written until
`:w` or `gs`.

The result buffer is the user's own, so only these keys are added to it:
the `c…` takes, `]h` / `[h`, `<Tab>`, `gs`, `gR`, `gb`, `gV`. `q`, `i`,
`f`, `R` and `<CR>` stay the user's (they edit text); a buffer-local
mapping of the user's on one of the added keys is put back when the
viewer closes. Every key is a `merge_*` keymap option.

## Files pane

`Conflicts N`: the files that were unmerged when the viewer opened, kept
for the whole visit, so resolved files stay in the list. Hidden when there
is only one, like in every diff of one file.

| Mark | Meaning |
|---|---|
| `✗ 2` | unmerged, 2 regions left in the result |
| `●` | unmerged, no regions left: ready to stage |
| `✓` | resolved |
| `⊘` | the special cases below |

When the last file is resolved the notice says what is next:
`All conflicts resolved · continue in the status`.

## Special cases

A file without two text sides has no result buffer; its result box shows
what happened and the choices instead.

| Case (stages) | Result box | Keys |
|---|---|---|
| deleted by them (1, 2) | `topic deleted src/old.lua; main changed it.` | `[cO] keep main's file` (`add`), `[cT] delete it` (`rm`) |
| deleted by us (1, 3) | `main deleted src/old.lua; topic changed it.` | `[cO] delete it`, `[cT] keep topic's file` (`checkout --theirs` + `add`) |
| added by both (2, 3) | the merge layout, no base | `gb` and `cm` refused |
| binary | `Binary file: take one side whole.` | `cO` / `cT` |
| symlink, submodule | `<Kind>: take one side whole.` | `cO` / `cT` |

## Opening it

| From | Key | Opens on |
|---|---|---|
| status, Conflicts section | `<CR>` on a file | that file (`o` still opens the file itself) |
| status, Conflicts section | `<CR>` on the section title | the first file |
| `:GG resolve [path]` | — | `path`, else the first file |
| `:GG resolve` in a buffer of a file in conflict | — | that file |

Refused with a notice: `No conflicts to resolve`. (Not done: an `R` key in
the status, which is its reload key, and the merge layout in `:GG diff`,
whose `git diff` has no diff for an unmerged file.)

## Git layer: `gg.git.conflict`

- `list(root)`: the unmerged paths (`ls-files -u -z`), each
  `{ path, stages = { [1]?, [2]?, [3]? }, kind }`; a stage is
  `{ mode, sha }`; `kind` is `"both_modified"`, `"both_added"`,
  `"deleted_by_us"`, `"deleted_by_them"`, `"both_deleted"`, `"added_by_us"`
  or `"added_by_them"`, from which stages exist.
- `versions(root, path)`: `{ base?, ours?, theirs? }`, each
  `{ text, mode, binary }` (`cat-file blob`); a missing stage is nil.
  `not_found` when the path is not unmerged.
- `take(root, paths, "ours"|"theirs")`: `checkout --ours|--theirs`, then
  `add`; a side that deleted the file: `rm`.
- `restore(root, paths)`: `checkout -m` with the conflict style above:
  the conflicts written again, the edits to the file discarded.
- `remove(root, paths)`: `rm` (delete/modify: delete the file).
- `style()`: the conflict style gg asks for (`"zdiff3"` or `"diff3"`).
- Marking resolved is `gg.git.stage.add`.

The runner adds `-c merge.conflictStyle=<style>` to commands run with
`opts.conflicts = true` (merge, rebase, cherry-pick, revert, stash
apply/pop, pull and `checkout -m`).

## UI layer

```
ui/diff/conflict.lua  pure: the regions of a file's lines; take a side
ui/diff/align.lua     pure: line maps and filler rows (vim.diff)
ui/diff/render.lua    + render_merge: the ours / theirs / base docs (pure)
ui/diff/merge.lua     the result box: attach, decorate, re-parse, detach
ui/diff/view.lua      chooses the layout; the merge boxes and keys
ui/git/resolve.lua    the git source: the files in conflict, spec.merge,
                      the side names, gs / cO / cT / gR
```

The viewer stays git-agnostic; a source gives a conflicted file with:

```lua
---@field merge? fun(dv, file, done: fun(m: gg.ui.diff.Merge|nil, err))

---@class gg.ui.diff.Merge
---@field path string            absolute path of the result
---@field ours gg.ui.diff.MergeSide
---@field theirs gg.ui.diff.MergeSide
---@field base gg.ui.diff.MergeSide|nil   nil: no common ancestor
---@field labels { ours: string, theirs: string, base?: string }

---@field message? string      not merged line by line: the result box says why
---@field choices? gg.ui.Hint[]  under the message: the source's keys

---@class gg.ui.diff.MergeSide
---@field lines string[]|nil     nil: no text (binary, deleted, a submodule)
---@field note? string           shown instead ("deleted in topic", "binary file")
```

and its actions (take a whole side, stage, recreate) through
`spec.actions` (`merge = true`: also in the result buffer), its file marks
through `spec.badges`.

## Highlights

All `default = true` links:

| Group | Default link |
|---|---|
| `GitlabMergeOurs` | `DiffChange` |
| `GitlabMergeTheirs` | `DiffAdd` |
| `GitlabMergeBase` | `DiffText` |
| `GitlabMergeOursSign` / `GitlabMergeTheirsSign` | the sign of a side's changed lines |
| `GitlabMergeCurrent` | `Visual` |
| `GitlabMergeMarker` | `Comment` |
| `GitlabMergeFiller` | `NonText` |
| `GitlabMergeResolved` | `DiagnosticOk` |
| `GitlabMergeConflict` | `DiagnosticError` |

## Phases

All four are done.

1. `gg.git.conflict` and the runner's conflict style; tests against real
   repositories (content, add/add, delete/modify, binary).
2. `ui/diff/conflict.lua` and `ui/diff/align.lua`, tested headless
   (merge, diff3, zdiff3 markers, CRLF, longer markers).
3. The merge layout of the viewer, the git source, the status entry and
   `:GG resolve`.
4. The special cases, the base box and the three-column layout.
