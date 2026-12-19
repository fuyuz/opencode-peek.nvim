---Runs `opencode run --format json` and turns its event stream into an answer.
local M = {}

---@class opencode_peek.Result
---@field text string The answer.
---@field session_id? string Pass back as `session_id` to continue the conversation.

---@class opencode_peek.Request
---@field prompt string Sent on stdin, so its size is not limited by the argument list.
---@field cwd string
---@field session_id? string
---@field on_progress? fun(msg: string) Called when opencode uses a tool.
---@field on_done fun(err?: string, result?: opencode_peek.Result) Called once, on the main loop.

---@class opencode_peek.Handle
---@field cancel fun(reason?: string)

---Requests that have not finished, so they can be stopped when Nvim exits.
---@type table<opencode_peek.Handle, true>
local running = {}

---@type integer?
local exit_hook

---@param req opencode_peek.Request
---@return string[]
function M.build_cmd(req)
  local opts = require('opencode-peek.config').options
  local cmd = { opts.cmd, 'run', '--format', 'json', '--archived', '--agent', opts.agent }
  if opts.model then
    vim.list_extend(cmd, { '--model', opts.model })
  end
  if req.session_id then
    vim.list_extend(cmd, { '--session', req.session_id })
  end
  vim.list_extend(cmd, opts.extra_args)
  return cmd
end

---Short description of a tool call for the progress line.
---@param part table
---@return string
local function describe_tool(part)
  local state = type(part.state) == 'table' and part.state or {}
  local detail = state.title
  if type(detail) ~= 'string' or detail == '' then
    local input = type(state.input) == 'table' and state.input or {}
    detail = input.command or input.filePath or input.path or input.pattern or ''
  end
  local name = type(part.tool) == 'string' and part.tool or 'tool'
  detail = tostring(detail):gsub('%s+', ' ')
  return detail ~= '' and (name .. ': ' .. detail) or name
end

---@param e any The `error` field of an error event.
---@return string
local function error_message(e)
  if type(e) == 'table' then
    for _, k in ipairs({ 'message', 'type' }) do
      if type(e[k]) == 'string' and e[k] ~= '' then
        return e[k]
      end
    end
  elseif type(e) == 'string' and e ~= '' then
    return e
  end
  return 'opencode reported an error'
end

---@class opencode_peek.Parser
---@field feed fun(line: string): string? Returns a progress message for tool calls.
---@field finish fun(): string?, opencode_peek.Result Returns `err, result`.

---Collects the state of one run from its JSON events.
---@return opencode_peek.Parser
function M.new_parser()
  local order, texts = {}, {}
  local session_id, err
  local self = {}

  function self.feed(line)
    if line:match('^%s*$') then
      return
    end
    local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if not ok or type(ev) ~= 'table' then
      return
    end
    if type(ev.sessionID) == 'string' then
      session_id = ev.sessionID
    end
    local part = type(ev.part) == 'table' and ev.part or {}
    if ev.type == 'text' and type(part.text) == 'string' then
      local id = part.id or (#order + 1)
      if texts[id] == nil then
        table.insert(order, id)
      end
      texts[id] = part.text
    elseif ev.type == 'tool_use' then
      return describe_tool(part)
    elseif ev.type == 'error' then
      err = error_message(ev.error)
    end
  end

  function self.finish()
    local chunks = {}
    for _, id in ipairs(order) do
      local t = vim.trim(texts[id])
      if t ~= '' then
        table.insert(chunks, t)
      end
    end
    return err, { text = table.concat(chunks, '\n\n'), session_id = session_id }
  end

  return self
end

---Starts one request. The callbacks of `req` are always called on the main loop.
---@param req opencode_peek.Request
---@return opencode_peek.Handle
function M.ask(req)
  local opts = require('opencode-peek.config').options
  local parser = M.new_parser()
  local pending = ''
  local done = false
  local proc ---@type vim.SystemObj?
  local timer ---@type uv.uv_timer_t?
  local handle = {} ---@type opencode_peek.Handle

  local function finish(err, result)
    if done then
      return
    end
    done = true
    running[handle] = nil
    if timer then
      timer:stop()
      timer:close()
      timer = nil
    end
    req.on_done(err, result)
  end

  local function feed(line)
    local progress = parser.feed(line)
    if progress and req.on_progress and not done then
      req.on_progress(progress)
    end
  end

  ---@param reason? string Reported as the error. Defaults to "cancelled".
  local cancelling = false
  function handle.cancel(reason)
    if done or cancelling then
      return
    end
    cancelling = true
    if proc then
      -- opencode runs in its own process group (`detach`), so this also stops
      -- anything it started.
      if not pcall(vim.uv.kill, -proc.pid, 'sigterm') then
        pcall(proc.kill, proc, 'sigterm')
      end
    end
    -- Report now rather than when the process exits: a child process that
    -- survived the signal could keep stdout open for a long time.
    local err = reason or 'cancelled'
    vim.schedule(function()
      finish(err)
    end)
  end

  local ok, res = pcall(vim.system, M.build_cmd(req), {
    cwd = req.cwd,
    stdin = req.prompt,
    text = true,
    detach = true,
    stdout = function(_, data)
      vim.schedule(function()
        if data == nil then
          if pending ~= '' then
            feed(pending)
            pending = ''
          end
          return
        end
        pending = pending .. data
        while true do
          local nl = pending:find('\n', 1, true)
          if not nl then
            break
          end
          feed(pending:sub(1, nl - 1))
          pending = pending:sub(nl + 1)
        end
      end)
    end,
  }, function(out)
    vim.schedule(function()
      if pending ~= '' then
        feed(pending)
        pending = ''
      end
      local err, result = parser.finish()
      if not err and (out.code ~= 0 or out.signal ~= 0) then
        local stderr = vim.trim(out.stderr or '')
        if stderr ~= '' then
          err = stderr
        elseif out.signal ~= 0 then
          err = 'opencode was killed by signal ' .. out.signal
        else
          err = 'opencode exited with code ' .. out.code
        end
      elseif not err and result.text == '' then
        err = 'opencode returned no answer'
      end
      finish(err, result)
    end)
  end)

  if not ok then
    vim.schedule(function()
      finish('failed to start opencode: ' .. tostring(res))
    end)
    return handle
  end

  proc = res
  running[handle] = true
  if not exit_hook then
    -- opencode runs detached, so Nvim would not stop it on exit.
    exit_hook = vim.api.nvim_create_autocmd('VimLeavePre', { callback = M.cancel_all })
  end
  timer = vim.uv.new_timer()
  timer:start(opts.timeout_ms, 0, function()
    vim.schedule(function()
      handle.cancel(string.format('timed out after %d ms', opts.timeout_ms))
    end)
  end)
  return handle
end

---Stops every request that is still running.
function M.cancel_all()
  for handle in pairs(running) do
    handle.cancel()
  end
end

return M
