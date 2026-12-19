---Runs `opencode run --format json` and turns its event stream into an answer.
local M = {}

---@class opencode_peek.Result
---@field text string The answer.
---@field session_id? string Pass back as `session_id` to continue the conversation.

---@class opencode_peek.Request
---@field prompt string
---@field cwd string
---@field session_id? string
---@field on_progress? fun(msg: string) Called when opencode uses a tool.
---@field on_done fun(err?: string, result?: opencode_peek.Result) Called once, on the main loop.

---@class opencode_peek.Handle
---@field cancel fun()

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
  -- `--` keeps a question that starts with "-" from being read as a flag.
  vim.list_extend(cmd, { '--', req.prompt })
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

---Collects the state of one run from its JSON events.
---`feed` returns a progress message for tool calls; `finish` returns `err, result`.
---@return { feed: fun(line: string): string?, finish: fun(): string?, opencode_peek.Result }
function M.new_parser()
  local order, texts = {}, {}
  local session_id, err
  local self = {}

  ---@param line string
  ---@return string? progress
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
      local e = ev.error
      err = type(e) == 'table' and (e.message or e.type) or tostring(e)
    end
  end

  ---@return string? err
  ---@return opencode_peek.Result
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
  local cancelled, done = false, false

  local function finish(err, result)
    if done then
      return
    end
    done = true
    req.on_done(err, result)
  end

  local function feed(line)
    local progress = parser.feed(line)
    if progress and req.on_progress and not done then
      req.on_progress(progress)
    end
  end

  local ok, proc = pcall(vim.system, M.build_cmd(req), {
    cwd = req.cwd,
    text = true,
    timeout = opts.timeout_ms,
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
      if cancelled then
        return finish('cancelled')
      end
      local err, result = parser.finish()
      if out.code == 124 then
        err = string.format('timed out after %d ms', opts.timeout_ms)
      elseif not err and out.code ~= 0 then
        local stderr = vim.trim(out.stderr or '')
        err = stderr ~= '' and stderr or ('opencode exited with code ' .. out.code)
      elseif not err and result.text == '' then
        err = 'opencode returned no answer'
      end
      finish(err, result)
    end)
  end)

  if not ok then
    vim.schedule(function()
      finish('failed to start opencode: ' .. tostring(proc))
    end)
    return { cancel = function() end }
  end

  return {
    cancel = function()
      if done or cancelled then
        return
      end
      cancelled = true
      pcall(proc.kill, proc, 'sigterm')
      -- Report now: the exit callback waits for stdout to close, which a child
      -- process that survived the signal could keep open.
      vim.schedule(function()
        finish('cancelled')
      end)
    end,
  }
end

return M
