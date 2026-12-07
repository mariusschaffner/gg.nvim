-- require("gg").setup(): the parts, the shared log, and keys moved in 2.0.
local gg = require("gg")
local log = require("gg.core.log")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      gg.setup({ log = { level = "off" } })
    end,
  },
})

T["defaults"] = function()
  eq(gg.setup(), true)
  eq(log.level(), "warn")
  eq(require("gg.config").log(), { level = "warn" })
  eq(require("gg.git.config").get(), { cmd = "git", timeout = 30, remote_timeout = 0 })
end

T["every part is applied"] = function()
  local sink = function() end
  eq(gg.setup({
    gitlab = { hosts = { ["gitlab.example.com"] = {} } },
    git = { cmd = "/usr/bin/git", timeout = 5 },
    log = { level = "debug", sink = sink },
  }), true)
  eq(log.level(), "debug")
  eq(vim.tbl_keys(require("gg.gitlab.config").get().hosts), { "gitlab.example.com" })
  eq(require("gg.git.config").get(), { cmd = "/usr/bin/git", timeout = 5, remote_timeout = 0 })
end

local invalid = {
  { "not a table", "nope", "(root)" },
  { "unknown top key", { colour = true }, "colour" },
  { "bad log level", { log = { level = "loud" } }, "log.level" },
  { "unknown log key", { log = { path = "x" } }, "log.path" },
  { "bad git cmd", { git = { cmd = "" } }, "git.cmd" },
  { "unknown git key", { git = { bin = "git" } }, "git.bin" },
  { "negative git timeout", { git = { timeout = -1 } }, "git.timeout" },
  { "gitlab not a table", { gitlab = 1 }, "gitlab" },
}

for _, c in ipairs(invalid) do
  T["invalid: " .. c[1]] = function()
    local ok, err = gg.setup(c[2])
    eq(ok, false)
    eq(err.kind, "validation")
    eq(err.details.key, c[3])
  end
end

T["keys of gg 1.x name their new place"] = function()
  for _, key in ipairs({ "hosts", "timeout", "retry", "curl", "transport" }) do
    local ok, err = gg.setup({ [key] = {} })
    eq(ok, false)
    eq(err.details.key, key)
    eq(err.message:find("gitlab." .. key, 1, true) ~= nil, true)
  end
end

T["a bad part keeps every previous part"] = function()
  gg.setup({ gitlab = { timeout = { total = 7 } }, git = { timeout = 9 }, log = { level = "error" } })
  local ok = gg.setup({ gitlab = { timeout = { total = 8 } }, git = { timeout = 10 }, log = { level = "loud" } })
  eq(ok, false)
  eq(require("gg.gitlab.config").get().timeout.total, 7)
  eq(require("gg.git.config").get().timeout, 9)
  eq(log.level(), "error")
end

T["the umbrella exposes only setup, version and the shared modules"] = function()
  local keys = vim.tbl_keys(gg)
  table.sort(keys)
  eq(keys, { "diff", "errors", "setup", "task", "version" })
end

return T
