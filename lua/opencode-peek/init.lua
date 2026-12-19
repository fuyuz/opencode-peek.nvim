---Ask opencode about code, inline.
---
---Each question starts a thread, anchored to a line by an extmark. The thread shows
---one virtual line under that line; opening it shows the whole conversation in a float.
local M = {}

local api = vim.api
local marker_ns = api.nvim_create_namespace('opencode-peek-marker')

---@class opencode_peek.Thread
---@field buf integer
---@field mark integer Extmark id in `marker_ns`.
---@field ctx opencode_peek.Context The code the first question was about.
---@field cwd string
---@field entries opencode_peek.Entry[]
---@field session_id? string
---@field handle? opencode_peek.Handle
---@field timer? uv.uv_timer_t
---@field frame integer
---@field progress? string
---@field view? opencode_peek.View
---@field inputting? boolean True while the follow-up input is open.
---@field deleted? boolean
---@field watch? { win: integer, cursor: integer[] } Where the cursor was when the question was sent.

---@type table<integer, table<integer, opencode_peek.Thread>> buffer -> extmark id -> thread
local threads = {}

---Overrides the default configuration. Calling it is optional.
---@param opts? opencode_peek.Config
function M.setup(opts)
  require('opencode-peek.config').setup(opts)
end

---True when the current window is a conversation window.
---@return boolean
local function in_view()
  return vim.bo.filetype == require('opencode-peek.ui').filetype
end

---@param thread opencode_peek.Thread
---@return integer? row 0-based; nil when the line was deleted
local function row_of(thread)
  if not api.nvim_buf_is_valid(thread.buf) then
    return
  end
  local pos = api.nvim_buf_get_extmark_by_id(thread.buf, marker_ns, thread.mark, { details = true })
  if pos[1] and not (pos[3] and pos[3].invalid) then
    return pos[1]
  end
end

---Display width of the indentation of a line.
---@param buf integer
---@param row integer 0-based
---@return integer
local function indent_of(buf, row)
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
  local ts = vim.bo[buf].tabstop
  local width = 0
  for c in line:match('^%s*'):gmatch('.') do
    width = c == '\t' and (width + ts - width % ts) or (width + 1)
  end
  return width
end

---@param thread opencode_peek.Thread
local function update_marker(thread)
  local row = row_of(thread)
  if not row then
    return
  end
  local ui = require('opencode-peek.ui')
  local last = thread.entries[#thread.entries]
  local icon, icon_hl
  if last.pending then
    icon, icon_hl = ui.spinner_frames[(thread.frame % #ui.spinner_frames) + 1], 'Comment'
  elseif last.error == 'cancelled' then
    icon, icon_hl = '-', 'Comment'
  elseif last.error then
    icon, icon_hl = '✗', 'DiagnosticError'
  else
    icon, icon_hl = '✓', 'DiagnosticOk'
  end
  local text = 'opencode: ' .. thread.entries[1].question:gsub('\n', ' ')
  if #thread.entries > 1 then
    text = text .. (' (+%d)'):format(#thread.entries - 1)
  end
  api.nvim_buf_set_extmark(thread.buf, marker_ns, row, 0, {
    id = thread.mark,
    invalidate = true,
    virt_lines = {
      { { string.rep(' ', indent_of(thread.buf, row)), '' }, { icon .. ' ', icon_hl }, { text, 'Comment' } },
    },
  })
end

---@param thread opencode_peek.Thread
---@param scroll_to_last? boolean
local function render(thread, scroll_to_last)
  if thread.deleted then
    return
  end
  update_marker(thread)
  if thread.view then
    thread.view:render(thread.entries, {
      frame = thread.frame,
      progress = thread.progress,
      scroll_to_last = scroll_to_last,
    })
  end
end

---@param thread opencode_peek.Thread
local function stop_timer(thread)
  if thread.timer then
    thread.timer:stop()
    thread.timer:close()
    thread.timer = nil
  end
end

local open_view, maybe_auto_open

---Shows the answer without focusing it, when the cursor is still where the question
---was sent from. Moving the cursor closes it again.
---@param thread opencode_peek.Thread
maybe_auto_open = function(thread)
  local watch = thread.watch
  thread.watch = nil
  if not watch or not require('opencode-peek.config').options.auto_open or thread.deleted then
    return
  end
  if api.nvim_get_current_win() ~= watch.win or api.nvim_get_current_buf() ~= thread.buf then
    return
  end
  if api.nvim_get_mode().mode ~= 'n' or not vim.deep_equal(api.nvim_win_get_cursor(0), watch.cursor) then
    return
  end
  for _, by_mark in pairs(threads) do
    for _, t in pairs(by_mark) do
      if t.view then
        return
      end
    end
  end
  open_view(thread, false)
end

---@param thread opencode_peek.Thread
---@param question string Shown to the user.
---@param prompt string Sent to opencode.
local function send(thread, question, prompt)
  ---@type opencode_peek.Entry
  local entry = { question = question, pending = true }
  table.insert(thread.entries, entry)
  thread.progress = nil
  render(thread, true)

  thread.timer = vim.uv.new_timer()
  thread.timer:start(
    100,
    100,
    vim.schedule_wrap(function()
      if thread.timer then
        thread.frame = thread.frame + 1
        render(thread)
      end
    end)
  )

  thread.handle = require('opencode-peek.backend').ask({
    prompt = prompt,
    cwd = thread.cwd,
    session_id = thread.session_id,
    on_progress = function(msg)
      thread.progress = msg
      render(thread)
    end,
    on_done = function(err, result)
      stop_timer(thread)
      thread.handle = nil
      entry.pending = false
      if result and result.session_id then
        thread.session_id = result.session_id
      end
      if err then
        entry.error = err
      else
        entry.answer = result.text
      end
      render(thread, true)
      maybe_auto_open(thread)
    end,
  })
end

---@param thread opencode_peek.Thread
local function close_view(thread)
  local view = thread.view
  thread.view = nil
  if view then
    pcall(api.nvim_del_augroup_by_id, view.augroup)
    view:close()
  end
end

---@param thread opencode_peek.Thread
local function delete(thread)
  if thread.deleted then
    return
  end
  thread.deleted = true
  stop_timer(thread)
  if thread.handle then
    thread.handle.cancel()
    thread.handle = nil
  end
  close_view(thread)
  if api.nvim_buf_is_valid(thread.buf) then
    pcall(api.nvim_buf_del_extmark, thread.buf, marker_ns, thread.mark)
  end
  if threads[thread.buf] then
    threads[thread.buf][thread.mark] = nil
  end
end

---@param thread opencode_peek.Thread
local function ask_more(thread)
  if thread.handle then
    vim.notify('opencode-peek: still waiting for the answer', vim.log.levels.WARN)
    return
  end
  local view = thread.view
  if not view then
    return
  end
  api.nvim_win_set_cursor(view.win, { api.nvim_buf_line_count(view.buf), 0 })
  thread.inputting = true
  require('opencode-peek.ui').input({
    title = 'Ask more',
    on_close = function()
      thread.inputting = false
    end,
  }, function(question)
    if thread.deleted then
      return
    end
    if thread.session_id then
      send(thread, question, question)
    else
      -- The first request never reached opencode: send the code again.
      send(thread, question, require('opencode-peek.context').build_prompt(thread.ctx, question))
    end
  end)
end

---Shows the conversation of `thread` in a float below its line.
---@param thread opencode_peek.Thread
---@param enter boolean Focus the float.
open_view = function(thread, enter)
  if thread.view and thread.view:is_open() then
    if enter then
      api.nvim_set_current_win(thread.view.win)
    end
    return
  end
  M.close()
  local row = row_of(thread)
  if not row then
    return
  end
  local source_buf = api.nvim_get_current_buf()
  local view = require('opencode-peek.ui').open_view(api.nvim_get_current_win(), row + 1, {
    close = function()
      close_view(thread)
    end,
    ask = function()
      ask_more(thread)
    end,
    cancel = function()
      if thread.handle then
        thread.handle.cancel()
      end
    end,
    delete = function()
      delete(thread)
    end,
  }, enter)
  view.augroup = api.nvim_create_augroup('opencode-peek-view-' .. view.win, { clear = true })
  thread.view = view
  render(thread, true)

  local function close_later()
    vim.schedule(function()
      if thread.view == view and not thread.inputting then
        close_view(thread)
      end
    end)
  end
  -- The float is a peek: leaving it closes it. The thread and its marker stay.
  api.nvim_create_autocmd('WinLeave', { group = view.augroup, buffer = view.buf, callback = close_later })
  -- Like a hover: moving in the code closes it.
  api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'InsertEnter', 'BufWinLeave' }, {
    group = view.augroup,
    buffer = source_buf,
    callback = close_later,
  })
  api.nvim_create_autocmd('WinClosed', {
    group = view.augroup,
    pattern = tostring(view.win),
    once = true,
    callback = function()
      if thread.view == view then
        thread.view = nil
      end
    end,
  })
end

---@param bufnr integer
---@param row integer 0-based
---@return opencode_peek.Thread?
local function thread_at(bufnr, row)
  local by_mark = threads[bufnr]
  if not by_mark then
    return
  end
  local marks = api.nvim_buf_get_extmarks(bufnr, marker_ns, { row, 0 }, { row, -1 }, { details = true })
  for i = #marks, 1, -1 do
    local thread = by_mark[marks[i][1]]
    if thread and not marks[i][4].invalid then
      return thread
    end
  end
end

---@param ctx opencode_peek.Context
---@return opencode_peek.Thread?
local function new_thread(ctx)
  local buf = ctx.bufnr
  if not api.nvim_buf_is_loaded(buf) then
    return
  end
  if not threads[buf] then
    threads[buf] = {}
    -- Unloading drops the extmarks (and their ids are reused), so the threads go too.
    api.nvim_create_autocmd('BufUnload', {
      buffer = buf,
      once = true,
      callback = function()
        for _, t in pairs(threads[buf] or {}) do
          delete(t)
        end
        threads[buf] = nil
      end,
    })
  end
  local anchor = math.min(ctx.cursor_line or ctx.end_line, api.nvim_buf_line_count(buf))
  local mark = api.nvim_buf_set_extmark(buf, marker_ns, anchor - 1, 0, { invalidate = true })
  ---@type opencode_peek.Thread
  local thread = { buf = buf, mark = mark, ctx = ctx, cwd = ctx.root, entries = {}, frame = 0 }
  threads[buf][mark] = thread
  return thread
end

---Asks a new question about the code under the cursor, or about `range`.
---The answer is kept under that line; see |opencode-peek.open()|.
---Without `question`, an input window asks for one.
---@param opts? { question?: string, range?: { [1]: integer, [2]: integer } }
function M.ask(opts)
  opts = opts or {}
  if in_view() then
    return M.close()
  end
  local config = require('opencode-peek.config').options
  local ctx = require('opencode-peek.context').collect({
    range = opts.range,
    context_lines = config.context_lines,
  })
  local function start(question)
    local thread = new_thread(ctx)
    if not thread then
      return
    end
    if api.nvim_get_current_buf() == ctx.bufnr then
      thread.watch = { win = api.nvim_get_current_win(), cursor = api.nvim_win_get_cursor(0) }
    end
    send(thread, question, require('opencode-peek.context').build_prompt(ctx, question))
  end
  if opts.question and vim.trim(opts.question) ~= '' then
    start(vim.trim(opts.question))
  else
    require('opencode-peek.ui').input({ title = 'Ask opencode' }, start)
  end
end

---Opens and focuses the conversation on the cursor line, if there is one.
---@return boolean opened
function M.open()
  local thread = thread_at(api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1] - 1)
  if not thread then
    return false
  end
  open_view(thread, true)
  return true
end

---Opens the conversation on the cursor line, or asks a new question when there is none.
---Inside the conversation window, closes it.
function M.peek()
  if in_view() then
    return M.close()
  end
  if not M.open() then
    M.ask()
  end
end

---Closes any open conversation window. Questions and answers are kept.
function M.close()
  for _, by_mark in pairs(threads) do
    for _, t in pairs(by_mark) do
      close_view(t)
    end
  end
end

---Removes all questions in a buffer and cancels their requests.
---@param bufnr? integer Defaults to the current buffer.
function M.clear(bufnr)
  bufnr = bufnr or api.nvim_get_current_buf()
  for _, t in pairs(threads[bufnr] or {}) do
    delete(t)
  end
end

return M
