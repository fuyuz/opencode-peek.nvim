local M = {}

---@class opencode_peek.UiConfig
---@field border string|string[] Border of the floating windows (see `:h nvim_open_win()`).
---@field max_width integer Maximum width of the answer window.
---@field max_height integer Maximum height of the answer window.
---@field input_width integer Width of the question input window.

---@class opencode_peek.Config
---@field cmd string Path to the opencode executable.
---@field agent string opencode agent used to answer.
---@field model? string Model in `provider/model` form. `nil` uses opencode's default.
---@field context_lines integer Lines sent above and below the cursor when nothing is selected.
---@field timeout_ms integer Kill the opencode process after this many milliseconds.
---@field extra_args string[] Extra arguments passed to `opencode run`.
---@field ui opencode_peek.UiConfig

---@type opencode_peek.Config
M.defaults = {
  cmd = 'opencode',
  agent = 'plan',
  model = nil,
  context_lines = 20,
  timeout_ms = 120000,
  extra_args = {},
  ui = {
    border = 'rounded',
    max_width = 80,
    max_height = 20,
    input_width = 60,
  },
}

---@type opencode_peek.Config
M.options = vim.deepcopy(M.defaults)

---@param ok boolean
---@param msg string
local function check(ok, msg)
  if not ok then
    error('opencode-peek: invalid config: ' .. msg, 0)
  end
end

local function is_pos_int(v)
  return type(v) == 'number' and v > 0 and math.floor(v) == v
end

---@param opts opencode_peek.Config
local function validate(opts)
  check(type(opts.cmd) == 'string' and opts.cmd ~= '', '`cmd` must be a non-empty string')
  check(type(opts.agent) == 'string' and opts.agent ~= '', '`agent` must be a non-empty string')
  check(opts.model == nil or type(opts.model) == 'string', '`model` must be a string or nil')
  check(type(opts.context_lines) == 'number' and opts.context_lines >= 0, '`context_lines` must be >= 0')
  check(is_pos_int(opts.timeout_ms), '`timeout_ms` must be a positive integer')
  check(vim.islist(opts.extra_args), '`extra_args` must be a list of strings')
  for _, a in ipairs(opts.extra_args) do
    check(type(a) == 'string', '`extra_args` must be a list of strings')
  end
  check(type(opts.ui) == 'table', '`ui` must be a table')
  check(type(opts.ui.border) == 'string' or type(opts.ui.border) == 'table', '`ui.border` must be a string or list')
  check(is_pos_int(opts.ui.max_width), '`ui.max_width` must be a positive integer')
  check(is_pos_int(opts.ui.max_height), '`ui.max_height` must be a positive integer')
  check(is_pos_int(opts.ui.input_width), '`ui.input_width` must be a positive integer')
end

---@param opts? table
function M.setup(opts)
  local merged = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), opts or {})
  validate(merged)
  M.options = merged
  M.user_opts = opts or {}
end

---Options as the user passed them to `setup()`, kept for `:checkhealth`.
---@type table
M.user_opts = {}

---Keys in `opts` that are not known options, as dotted paths. Used by `:checkhealth`.
---@param opts table
---@param defaults? table
---@param prefix? string
---@return string[]
function M.unknown_keys(opts, defaults, prefix)
  defaults = defaults or M.defaults
  local unknown = {}
  for k, v in pairs(opts) do
    local path = (prefix or '') .. tostring(k)
    local known = defaults[k] ~= nil or (defaults == M.defaults and k == 'model')
    if not known then
      table.insert(unknown, path)
    elseif type(v) == 'table' and type(defaults[k]) == 'table' and not vim.islist(defaults[k]) and k ~= 'border' then
      vim.list_extend(unknown, M.unknown_keys(v, defaults[k], path .. '.'))
    end
  end
  table.sort(unknown)
  return unknown
end

return M
