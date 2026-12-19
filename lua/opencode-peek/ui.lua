---Floating windows: the question input and the answer view.
local M = {}

local ns = vim.api.nvim_create_namespace('opencode-peek')
local api = vim.api

M.filetype = 'opencode-peek'

local function ui_opts()
  return require('opencode-peek.config').options.ui
end

---@param buf integer
---@param mode string|string[]
---@param lhs string
---@param rhs function
---@param desc string
local function map(buf, mode, lhs, rhs, desc)
  vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true, silent = true, desc = desc })
end

---Opens a one-line input just below the cursor.
---`on_submit` receives the trimmed text; it is not called when the input is empty or cancelled.
---`opts.on_close` is called whenever the input closes, before `on_submit`.
---@param opts { title: string, on_close?: fun() }
---@param on_submit fun(text: string)
function M.input(opts, on_submit)
  local prev = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  local win = api.nvim_open_win(buf, true, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = math.max(10, math.min(ui_opts().input_width, vim.o.columns - 4)),
    height = 1,
    style = 'minimal',
    border = ui_opts().border,
    title = ' ' .. opts.title .. ' ',
    title_pos = 'left',
    zindex = 60,
  })
  vim.wo[win].wrap = false
  vim.cmd.startinsert()

  local closed = false
  ---@param text? string
  local function close(text)
    if closed then
      return
    end
    closed = true
    vim.cmd.stopinsert()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
    if api.nvim_win_is_valid(prev) then
      api.nvim_set_current_win(prev)
    end
    if opts.on_close then
      opts.on_close()
    end
    text = text and vim.trim(text) or ''
    if text ~= '' then
      on_submit(text)
    end
  end

  map(buf, { 'i', 'n' }, '<CR>', function()
    close(api.nvim_get_current_line())
  end, 'Send question')
  map(buf, 'n', '<Esc>', close, 'Cancel')
  map(buf, 'n', 'q', close, 'Cancel')
  map(buf, 'i', '<C-c>', close, 'Cancel')
  api.nvim_create_autocmd('WinLeave', {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(close)
    end,
  })
end

---@class opencode_peek.Entry
---@field question string
---@field answer? string
---@field error? string
---@field pending? boolean

---@class opencode_peek.View
---@field buf integer
---@field win integer
---@field source_win integer
local View = {}
View.__index = View

local spinner_frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

---Opens the answer window below `anchor_line` of `source_win`, and focuses it.
---@param source_win integer
---@param anchor_line integer 1-based.
---@param keys { close: fun(), ask: fun(), cancel: fun(), delete: fun() }
---@return opencode_peek.View
function M.open_view(source_win, anchor_line, keys)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false

  local win = api.nvim_open_win(buf, true, {
    relative = 'win',
    win = source_win,
    bufpos = { anchor_line - 1, 0 },
    row = 1,
    col = 0,
    width = 40,
    height = 1,
    style = 'minimal',
    border = ui_opts().border,
    title = ' opencode ',
    title_pos = 'left',
    footer = ' q close · i ask more · <C-c> cancel · D delete ',
    footer_pos = 'right',
    zindex = 50,
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].breakindent = true
  vim.wo[win].conceallevel = 2
  vim.wo[win].concealcursor = 'n'

  map(buf, 'n', 'q', keys.close, 'Close')
  map(buf, 'n', '<Esc>', keys.close, 'Close')
  map(buf, 'n', 'i', keys.ask, 'Ask a follow-up question')
  map(buf, 'n', '<C-c>', keys.cancel, 'Cancel the running request')
  map(buf, 'n', 'D', keys.delete, 'Delete this question and its answer')

  -- Set the filetype last, so FileType autocommands of the user win. |lua-plugin-filetype|
  vim.treesitter.language.register('markdown', M.filetype)
  vim.bo[buf].filetype = M.filetype
  if not pcall(vim.treesitter.start, buf, 'markdown') then
    vim.bo[buf].syntax = 'markdown'
  end

  return setmetatable({ buf = buf, win = win, source_win = source_win }, View)
end

---@return boolean
function View:is_open()
  return api.nvim_win_is_valid(self.win)
end

function View:close()
  if self:is_open() then
    api.nvim_win_close(self.win, true)
  end
end

---@param lines string[]
---@return integer width, integer height
local function size_for(lines)
  local max_width = math.max(20, math.min(ui_opts().max_width, vim.o.columns - 4))
  local width = 40
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l) + 1)
  end
  width = math.min(width, max_width)

  local height = 0
  for _, l in ipairs(lines) do
    height = height + math.max(1, math.ceil(vim.fn.strdisplaywidth(l) / width))
  end
  local max_height = math.max(1, math.min(ui_opts().max_height, vim.o.lines - 6))
  return width, math.max(1, math.min(height, max_height))
end

---@param s string
---@return string[]
local function split(s)
  return vim.split(s, '\n', { plain = true })
end

---@param entries opencode_peek.Entry[]
---@param status string Text shown while the last entry is pending.
---@return string[] lines, { [1]: integer, [2]: string }[] highlights, integer[] question_rows
local function layout(entries, status)
  local lines, hls, questions = {}, {}, {}
  for i, e in ipairs(entries) do
    if i > 1 then
      vim.list_extend(lines, { '', '---', '' })
    end
    table.insert(questions, #lines)
    table.insert(lines, '**Q:** ' .. e.question:gsub('\n', ' '))
    table.insert(lines, '')
    if e.pending then
      table.insert(hls, { #lines, 'Comment' })
      table.insert(lines, status)
    elseif e.error then
      for _, l in ipairs(split(e.error)) do
        table.insert(hls, { #lines, e.error == 'cancelled' and 'Comment' or 'DiagnosticError' })
        table.insert(lines, l)
      end
    else
      vim.list_extend(lines, split(e.answer or ''))
    end
  end
  return lines, hls, questions
end

---Redraws the conversation.
---@param entries opencode_peek.Entry[]
---@param opts { frame: integer, progress?: string, scroll_to_last?: boolean }
function View:render(entries, opts)
  if not self:is_open() then
    return
  end
  local status = spinner_frames[(opts.frame % #spinner_frames) + 1] .. ' ' .. (opts.progress or 'thinking…')
  local lines, hls, questions = layout(entries, status)

  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
  vim.bo[self.buf].modifiable = false
  api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    api.nvim_buf_set_extmark(self.buf, ns, h[1], 0, { line_hl_group = h[2] })
  end

  local width, height = size_for(lines)
  api.nvim_win_set_config(self.win, { width = width, height = height })

  if opts.scroll_to_last and #questions > 0 then
    local row = questions[#questions] + 1
    api.nvim_win_set_cursor(self.win, { row, 0 })
    api.nvim_win_call(self.win, function()
      vim.cmd('normal! zt')
    end)
  end
end

M.View = View
M.spinner_frames = spinner_frames

return M
