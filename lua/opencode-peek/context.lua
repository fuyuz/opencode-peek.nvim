local M = {}

---@class opencode_peek.Context
---@field bufnr integer
---@field root string Directory opencode runs in.
---@field path string File path relative to `root` when possible.
---@field filetype string
---@field start_line integer 1-based, inclusive.
---@field end_line integer 1-based, inclusive.
---@field cursor_line? integer Set when the context is the area around the cursor.
---@field lines string[]

---@param bufnr integer
---@return string
function M.project_root(bufnr)
  return vim.fs.root(bufnr, '.git') or vim.fn.getcwd()
end

---@param path string
---@param root string
---@return string
local function relative(path, root)
  if path == '' then
    return '[No Name]'
  end
  local prefix = root:gsub('/$', '') .. '/'
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
  return path
end

---Collects the code the question is about.
---With `range`, that range is used; otherwise `context_lines` around the cursor.
---@param opts { bufnr?: integer, range?: { [1]: integer, [2]: integer }, context_lines: integer }
---@return opencode_peek.Context
function M.collect(opts)
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local s, e, cursor_line
  if opts.range then
    s, e = math.min(opts.range[1], opts.range[2]), math.max(opts.range[1], opts.range[2])
  else
    cursor_line = vim.api.nvim_win_get_cursor(0)[1]
    s = math.max(1, cursor_line - opts.context_lines)
    e = math.min(line_count, cursor_line + opts.context_lines)
  end
  s = math.max(1, s)
  e = math.min(line_count, e)

  local root = M.project_root(bufnr)
  return {
    bufnr = bufnr,
    root = root,
    path = relative(vim.api.nvim_buf_get_name(bufnr), root),
    filetype = vim.bo[bufnr].filetype,
    start_line = s,
    end_line = e,
    cursor_line = cursor_line,
    lines = vim.api.nvim_buf_get_lines(bufnr, s - 1, e, false),
  }
end

---A code fence longer than any backtick run inside `lines`.
---@param lines string[]
---@return string
local function fence_for(lines)
  local longest = 0
  for _, l in ipairs(lines) do
    for run in l:gmatch('`+') do
      longest = math.max(longest, #run)
    end
  end
  return string.rep('`', math.max(3, longest + 1))
end

---Builds the first message of a conversation.
---@param ctx opencode_peek.Context
---@param question string
---@return string
function M.build_prompt(ctx, question)
  local width = #tostring(ctx.end_line)
  local numbered = {}
  for i, l in ipairs(ctx.lines) do
    local lnum = ctx.start_line + i - 1
    local mark = lnum == ctx.cursor_line and '>' or ' '
    numbered[i] = string.format('%s%' .. width .. 'd| %s', mark, lnum, l)
  end
  local fence = fence_for(ctx.lines)

  local where
  if ctx.cursor_line then
    where = string.format(
      'Lines %d-%d around the cursor (the cursor is on line %d, marked with ">"):',
      ctx.start_line,
      ctx.end_line,
      ctx.cursor_line
    )
  else
    where = string.format('Selected lines %d-%d:', ctx.start_line, ctx.end_line)
  end

  return table.concat({
    'I am reading code in my editor and have a question about it.',
    '',
    string.format('File: %s (filetype: %s)', ctx.path, ctx.filetype ~= '' and ctx.filetype or 'unknown'),
    where,
    fence .. ctx.filetype,
    table.concat(numbered, '\n'),
    fence,
    '',
    'Question: ' .. question,
    '',
    'Answer concisely, in the same language as the question. Do not modify any files.',
  }, '\n')
end

return M
