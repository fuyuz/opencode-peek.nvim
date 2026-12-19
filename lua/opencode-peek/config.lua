local M = {}

---@class opencode_peek.UiConfig
---@field border string|string[] Border of the floating windows (see `:h nvim_open_win()`).
---@field max_width integer Maximum width of the answer window.
---@field max_height integer Maximum height of the answer window.
---@field input_width integer Width of the question input window.
---@field layout 'float'|'panel' Where answers are shown: a float under the line, or a side panel.
---@field panel_width number Width of the side panel: a fraction of the screen below 1, else columns.

---@class opencode_peek.Config
---@field cmd string Path to the opencode executable.
---@field agent string opencode agent used to answer.
---@field model? string Model in `provider/model` form. `nil` uses opencode's default.
---@field context_lines integer Lines sent above and below the cursor when nothing is selected.
---@field auto_open boolean Show the answer when it arrives if the cursor has not moved.
---@field timeout_ms integer Kill the opencode process after this many milliseconds.
---@field extra_args string[] Extra arguments passed to `opencode run`.
---@field ui opencode_peek.UiConfig

---@type opencode_peek.Config
M.defaults = {
  cmd = 'opencode',
  agent = 'plan',
  model = nil,
  context_lines = 20,
  auto_open = true,
  timeout_ms = 120000,
  extra_args = {},
  ui = {
    border = 'rounded',
    max_width = 80,
    max_height = 20,
    input_width = 60,
    layout = 'float',
    panel_width = 0.3,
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

local function is_int(v)
  return type(v) == 'number' and math.floor(v) == v
end

local function is_pos_int(v)
  return is_int(v) and v > 0
end

---@param opts opencode_peek.Config
local function validate(opts)
  check(type(opts.cmd) == 'string' and opts.cmd ~= '', '`cmd` must be a non-empty string')
  check(type(opts.agent) == 'string' and opts.agent ~= '', '`agent` must be a non-empty string')
  check(opts.model == nil or (type(opts.model) == 'string' and opts.model ~= ''), '`model` must be a non-empty string or nil')
  check(is_int(opts.context_lines) and opts.context_lines >= 0, '`context_lines` must be an integer >= 0')
  check(type(opts.auto_open) == 'boolean', '`auto_open` must be a boolean')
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
  check(opts.ui.layout == 'float' or opts.ui.layout == 'panel', "`ui.layout` must be 'float' or 'panel'")
  local pw = opts.ui.panel_width
  check(
    type(pw) == 'number' and pw > 0 and (pw < 1 or is_int(pw)),
    '`ui.panel_width` must be a fraction between 0 and 1, or a positive integer'
  )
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
