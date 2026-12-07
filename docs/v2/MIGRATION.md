# Migrating from gg 1.x to 2.0

gg 2.0 is a git and GitLab client. The GitLab API layer is unchanged in
behavior, but it moved to its own namespace, and the configuration is now one
call for every layer.

## Configuration

The GitLab options moved under `gitlab`. `log` stays at the top (it is shared
by every layer), and `git` is new.

```lua
-- 1.x
require("gg").setup({
  hosts = { ["gitlab.example.com"] = { token = "..." } },
  timeout = { total = 120 },
  log = { level = "info" },
})

-- 2.0
require("gg").setup({
  gitlab = {
    hosts = { ["gitlab.example.com"] = { token = "..." } },
    timeout = { total = 120 },
  },
  log = { level = "info" },
})
```

Passing `hosts`, `timeout`, `retry`, `curl` or `transport` at the top level is
a `validation` error whose message names the new key, so a forgotten config
fails loudly instead of being ignored.

`require("gg.ui").setup()` is unchanged.

## The API

Everything that was on `require("gg")` and is GitLab-specific is now on
`require("gg.gitlab")`. There is no compatibility shim.

| 1.x | 2.0 |
|---|---|
| `require("gg").issues`, `.merge_requests`, … (every resource) | `require("gg.gitlab").issues`, … |
| `require("gg").config.get/host/hosts` | `require("gg.gitlab").config.get/host/hosts` |
| `require("gg").context` | `require("gg.gitlab").context` |
| `require("gg").testing.fake_backend` | `require("gg.gitlab").testing.fake_backend` |
| `require("gg").diff.line_position` (and `range_`, `file_`) | `require("gg.gitlab").diff.line_position` |
| `require("gg").diff.parse` | `require("gg").diff.parse` (also `gg.gitlab.diff.parse`) |
| `require("gg").task`, `.errors` | unchanged (also on `gg.gitlab` and `gg.git`) |
| `require("gg").setup` | unchanged, with the new shape above |

Internal modules moved too (`gg.resources.*` → `gg.gitlab.resources.*` and so
on); they were never a stable surface.

## Commands

`:Gitlab` works as before. `:GG` is new: the status of the local repository,
with subcommands for the other git and GitLab views (`:help :GG`).
