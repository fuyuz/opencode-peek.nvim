---Windows: the question input, the answer float and the side panel.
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
  ---@param go_back boolean Return to the window the input was opened from.
  local function close(text, go_back)
    if closed then
      return
    end
    closed = true
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
    if go_back and api.nvim_win_is_valid(prev) then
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

  ---Leaves Insert mode first, so that leaving it does not move the cursor of `prev`.
  ---@param text? string
  local function finish(text)
    if api.nvim_get_mode().mode:sub(1, 1) == 'i' then
      vim.cmd.stopinsert()
      vim.schedule(function()
        close(text, true)
      end)
    else
      close(text, true)
    end
  end

  map(buf, { 'i', 'n' }, '<CR>', function()
    finish(api.nvim_get_current_line())
  end, 'Send question')
  map(buf, { 'i', 'n' }, '<Esc>', finish, 'Cancel')
  map(buf, 'i', '<C-c>', finish, 'Cancel')
  map(buf, 'n', 'q', finish, 'Cancel')
  -- Leaving by other means (mouse, <C-w>) cancels and stays where the user went.
  api.nvim_create_autocmd('WinLeave', {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        close(nil, false)
      end)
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
---@field kind 'float'|'panel'
---@field augroup? integer Autocommands that close the window; owned by the caller.
local View = {}
View.__index = View

local hints = 'q close · i ask more · <C-c> cancel · D delete'
local footer = ' ' .. hints .. ' '

local spinner_frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }

---Sets window options for the current buffer of `win` only, so that another buffer
---shown in the window later gets the usual values back.
---@param win integer
---@param opts table<string, any>
local function set_local(win, opts)
  for name, value in pairs(opts) do
    api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
  end
end

---@param buf integer
---@param win integer
---@param keys { close: fun(), ask: fun(), cancel: fun(), delete: fun() }
---@param esc_closes boolean
local function setup_window(buf, win, keys, esc_closes)
  set_local(win, { wrap = true, linebreak = true, breakindent = true, conceallevel = 2, concealcursor = 'n' })

  map(buf, 'n', 'q', keys.close, 'Close')
  if esc_closes then
    map(buf, 'n', '<Esc>', keys.close, 'Close')
  end
  map(buf, 'n', 'i', keys.ask, 'Ask a follow-up question')
  map(buf, 'n', '<C-c>', keys.cancel, 'Cancel the running request')
  map(buf, 'n', 'D', keys.delete, 'Delete this question and its answer')

  -- So that a user's FileType autocommand that starts Tree-sitter picks markdown too.
  vim.treesitter.language.register('markdown', M.filetype)
  if not pcall(vim.treesitter.start, buf, 'markdown') then
    vim.bo[buf].syntax = 'markdown'
  end
  -- Set the filetype last, so FileType autocommands of the user win. |lua-plugin-filetype|
  vim.bo[buf].filetype = M.filetype
end

---@return integer
local function new_buf()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  return buf
end

---Opens the answer window below `anchor_line` of `source_win`.
---@param source_win integer
---@param anchor_line integer 1-based.
---@param keys { close: fun(), ask: fun(), cancel: fun(), delete: fun() }
---@param enter boolean Focus the window.
---@return opencode_peek.View
function M.open_view(source_win, anchor_line, keys, enter)
  local buf = new_buf()
  local win = api.nvim_open_win(buf, enter, {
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
    footer = footer,
    footer_pos = 'right',
    zindex = 50,
  })
  setup_window(buf, win, keys, true)
  return setmetatable({ buf = buf, win = win, kind = 'float' }, View)
end

---Width of the side panel in columns, from `ui.panel_width`.
---@return integer
function M.panel_width()
  local w = ui_opts().panel_width
  if w < 1 then
    w = math.floor(vim.o.columns * w + 0.5)
  end
  return math.max(10, math.min(w, vim.o.columns - 10))
end

---Opens the side panel at the right edge of the screen.
---@param keys { close: fun(), ask: fun(), cancel: fun(), delete: fun() }
---@param enter boolean Focus the window.
---@return opencode_peek.View
function M.open_panel(keys, enter)
  local buf = new_buf()
  local win = api.nvim_open_win(buf, enter, { split = 'right', win = -1, width = M.panel_width() })
  set_local(win, {
    number = false,
    relativenumber = false,
    signcolumn = 'no',
    foldcolumn = '0',
    statuscolumn = '',
    colorcolumn = '',
    cursorline = false,
    list = false,
    spell = false,
    foldenable = false,
    winfixwidth = true,
    winfixbuf = true,
    -- Cut from the right when the panel is narrow, keeping the most used keys.
    winbar = ' i ask · D del · q close · <C-c> cancel%<',
    statusline = ' opencode',
  })
  setup_window(buf, win, keys, false)
  return setmetatable({ buf = buf, win = win, kind = 'panel' }, View)
end

---Turns the panel window into an ordinary window with an empty buffer. For when it
---cannot be closed, because it is the last window.
---@param view opencode_peek.View
function M.release_panel(view)
  set_local(view.win, { winfixbuf = false, winfixwidth = false })
  api.nvim_win_set_buf(view.win, api.nvim_create_buf(true, false))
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
  -- Wide enough for the footer, so the key hints are not cut off.
  local width = vim.fn.strdisplaywidth(footer) + 1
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

  if self.kind == 'float' then
    local width, height = size_for(lines)
    api.nvim_win_set_config(self.win, { width = width, height = height })
  end

  if opts.scroll_to_last and #questions > 0 then
    local row = questions[#questions] + 1
    api.nvim_win_set_cursor(self.win, { row, 0 })
    api.nvim_win_call(self.win, function()
      vim.cmd('normal! zt')
    end)
  end
end

---Shows `text` instead of a conversation.
---@param text string
function View:render_empty(text)
  if not self:is_open() then
    return
  end
  vim.bo[self.buf].modifiable = true
  api.nvim_buf_set_lines(self.buf, 0, -1, false, { text })
  vim.bo[self.buf].modifiable = false
  api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  api.nvim_buf_set_extmark(self.buf, ns, 0, 0, { line_hl_group = 'Comment' })
end

M.View = View
M.spinner_frames = spinner_frames

return M
