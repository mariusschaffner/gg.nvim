-- The `gitlab` part of require("gg").setup().
local config = require("gg.gitlab.config")
local gg = require("gg")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      gg.setup({ log = { level = "off" } })
    end,
  },
})

local function setup(opts)
  return gg.setup({ gitlab = opts, log = { level = "off" } })
end

T["defaults"] = function()
  eq(setup(), true)
  local c = config.get()
  eq(c.hosts, {}) -- no default instance
  eq(c.timeout, { connect = 10, total = 60, stall = 30 })
  eq(c.retry, { max_attempts = 3, base_delay_ms = 500, max_delay_ms = 30000, max_retry_after_s = 60 })
  eq(c.curl.cmd, "curl")
  eq(c.transport.backend, "curl")
  eq(c.log, nil) -- the log is shared: require("gg").setup({ log = ... })
end

T["merging hosts, timeouts and retry"] = function()
  local ok = setup({
    hosts = {
      ["GitLab.Example.com"] = { base_url = "https://gitlab.example.com/gitlab///", aliases = { "SSH.example.com" } },
    },
    timeout = { total = 120 },
    retry = { max_attempts = 5 },
  })
  eq(ok, true)
  local c = config.get()
  eq(vim.tbl_keys(c.hosts), { "gitlab.example.com" })
  eq(c.hosts["gitlab.example.com"].base_url, "https://gitlab.example.com/gitlab")
  eq(c.hosts["gitlab.example.com"].aliases, { "ssh.example.com" })
  eq(c.timeout, { connect = 10, total = 120, stall = 30 })
  eq(c.retry.max_attempts, 5)
  eq(c.retry.base_delay_ms, 500)
end

T["a host defaults its base_url to https://<host>; false removes it"] = function()
  setup({ hosts = { ["gitlab.com"] = {}, ["x.example.com"] = false } })
  eq(config.get().hosts, { ["gitlab.com"] = { base_url = "https://gitlab.com", aliases = {} } })
end

T["host(): listed, alias, unlisted and per-host overrides"] = function()
  setup({
    hosts = {
      ["gitlab.example.com"] = {
        token = "tok-123456",
        aliases = { "ssh.example.com" },
        timeout = { total = 5 },
        retry = { max_attempts = 1 },
      },
    },
  })
  local h = config.host("GITLAB.example.com")
  eq(h.name, "gitlab.example.com")
  eq(h.base_url, "https://gitlab.example.com")
  eq(h.token, "tok-123456")
  eq(h.listed, true)
  eq(h.timeout, { connect = 10, total = 5, stall = 30 })
  eq(h.retry.max_attempts, 1)

  local a = config.host("ssh.example.com")
  eq(a.name, "gitlab.example.com")
  eq(a.listed, true)

  local u, err = config.host("other.example.org")
  eq(u, nil)
  eq(err.kind, "validation")
  eq(err.details.host, "other.example.org")
end

T["host(): rejects non-host values"] = function()
  for _, bad in ipairs({ "https://gitlab.com", "gitlab.com/x", "gitlab.com:443", "", 42 }) do
    local h, err = config.host(bad)
    eq(h, nil)
    eq(err.kind, "validation")
  end
end

T["hosts(): shape for context.parse"] = function()
  setup({ hosts = { ["h.example.com"] = { base_url = "https://h.example.com/root", aliases = { "a.example.com" } } } })
  eq(config.hosts()["h.example.com"], { base_url = "https://h.example.com/root", aliases = { "a.example.com" } })
end

local invalid = {
  { "not a table", "nope", "gitlab" },
  { "unknown top key", { colour = true }, "gitlab.colour" },
  { "hosts not a table", { hosts = 1 }, "gitlab.hosts" },
  { "host with scheme", { hosts = { ["https://x"] = {} } }, "gitlab.hosts.https://x" },
  { "host with port", { hosts = { ["x.com:8443"] = {} } }, "gitlab.hosts.x.com:8443" },
  { "unknown host key", { hosts = { ["x.com"] = { url = "y" } } }, "gitlab.hosts.x.com.url" },
  { "bad base_url", { hosts = { ["x.com"] = { base_url = "ftp://x.com" } } }, "gitlab.hosts.x.com.base_url" },
  { "bad token type", { hosts = { ["x.com"] = { token = 123 } } }, "gitlab.hosts.x.com.token" },
  { "bad alias", { hosts = { ["x.com"] = { aliases = { "a b" } } } }, "gitlab.hosts.x.com.aliases[1]" },
  { "negative timeout", { timeout = { total = -1 } }, "gitlab.timeout.total" },
  { "unknown timeout key", { timeout = { read = 1 } }, "gitlab.timeout.read" },
  { "zero attempts", { retry = { max_attempts = 0 } }, "gitlab.retry.max_attempts" },
  { "fractional attempts", { retry = { max_attempts = 1.5 } }, "gitlab.retry.max_attempts" },
  { "empty curl cmd", { curl = { cmd = "" } }, "gitlab.curl.cmd" },
  { "bad backend", { transport = { backend = "wget" } }, "gitlab.transport.backend" },
  { "per-host retry", { hosts = { ["x.com"] = { retry = { base_delay_ms = -5 } } } }, "gitlab.hosts.x.com.retry.base_delay_ms" },
}

for _, c in ipairs(invalid) do
  T["invalid: " .. c[1]] = function()
    local ok, err = setup(c[2])
    eq(ok, false)
    eq(err.kind, "validation")
    eq(err.details.key, c[3])
  end
end

T["failure keeps the previous config"] = function()
  setup({ timeout = { total = 7 } })
  local ok = setup({ timeout = { total = -1 } })
  eq(ok, false)
  eq(config.get().timeout.total, 7)
end

T["get() returns an isolated copy, but shares the backend"] = function()
  local backend = { send = function() end }
  setup({ hosts = { ["gitlab.example.com"] = {} }, transport = { backend = backend } })
  local c = config.get()
  c.timeout.total = 999
  c.hosts["gitlab.example.com"].base_url = "https://evil.example.com"
  eq(config.get().timeout.total, 60)
  eq(config.host("gitlab.example.com").base_url, "https://gitlab.example.com")
  eq(config.get().transport.backend == backend, true)
  eq(config.backend() == backend, true)
end

T["tokens never appear in validation errors"] = function()
  local ok, err = setup({ hosts = { ["x.com"] = { token = "glpat-supersecret", bogus = true } } })
  eq(ok, false)
  eq(vim.inspect(err):find("supersecret", 1, true), nil)
end

return T
