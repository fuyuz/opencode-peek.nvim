-- Run with: nvim --clean --headless -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, 'S').source:sub(2))))
vim.opt.rtp:prepend(root)
vim.cmd('runtime plugin/opencode-peek.lua')

local fake = root .. '/tests/fake-opencode'
local args_file = vim.fn.tempname()
local stdin_file = vim.fn.tempname()
vim.env.FAKE_ARGS_FILE = args_file
vim.env.FAKE_STDIN_FILE = stdin_file

local failures, count = 0, 0
local code_buf

local function test(name, fn)
  count = count + 1
  -- Fresh state for every test.
  pcall(function()
    require('opencode-peek').close()
    if code_buf and vim.api.nvim_buf_is_valid(code_buf) then
      require('opencode-peek').clear(code_buf)
    end
  end)
  vim.cmd('silent! tabonly | silent! only | enew!')
  vim.env.FAKE_MODE = nil
  require('opencode-peek').setup({ cmd = fake, timeout_ms = 5000 })
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    io.write('ok   ', name, '\n')
  else
    failures = failures + 1
    io.write('FAIL ', name, '\n', tostring(err), '\n')
  end
end

local function eq(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    error(('%sexpected %s, got %s'):format(msg and (msg .. ': ') or '', vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function contains(haystack, needle)
  if not haystack:find(needle, 1, true) then
    error(('expected %s to contain %s'):format(vim.inspect(haystack), vim.inspect(needle)), 2)
  end
end

local function wait_for(cond, msg)
  if not vim.wait(5000, cond, 10) then
    error('timed out waiting for ' .. msg, 2)
  end
end

local function peek_win()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(w)
    if vim.bo[buf].filetype == 'opencode-peek' then
      return w, buf
    end
  end
end

local function peek_text()
  local _, buf = peek_win()
  return buf and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') or ''
end

local function read_args()
  return vim.fn.readfile(args_file)
end

---The prompt the fake opencode received on stdin.
local function read_prompt()
  return table.concat(vim.fn.readfile(stdin_file), '\n')
end

local function set_buffer(lines, ft)
  code_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.filetype = ft or ''
end

-- config -------------------------------------------------------------------

test('setup rejects invalid options', function()
  local ok, err = pcall(require('opencode-peek.config').setup, { timeout_ms = -1 })
  eq(false, ok)
  contains(err, 'timeout_ms')
end)

test('unknown_keys finds typos, including nested ones', function()
  local config = require('opencode-peek.config')
  eq({ 'agnet', 'ui.max_widht' }, config.unknown_keys({ agnet = 'x', model = 'a/b', ui = { max_widht = 1 } }))
end)

-- context ------------------------------------------------------------------

test('collect uses the lines around the cursor', function()
  set_buffer({ 'a', 'b', 'c', 'd', 'e' })
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  local ctx = require('opencode-peek.context').collect({ context_lines = 1 })
  eq({ 2, 4, 3 }, { ctx.start_line, ctx.end_line, ctx.cursor_line })
  eq({ 'b', 'c', 'd' }, ctx.lines)
end)

test('collect uses the range when given', function()
  set_buffer({ 'a', 'b', 'c', 'd', 'e' })
  local ctx = require('opencode-peek.context').collect({ range = { 4, 2 }, context_lines = 0 })
  eq({ 2, 4 }, { ctx.start_line, ctx.end_line })
  eq(nil, ctx.cursor_line)
end)

test('build_prompt numbers lines and marks the cursor', function()
  local prompt = require('opencode-peek.context').build_prompt({
    bufnr = 0,
    root = '/x',
    path = 'a.lua',
    filetype = 'lua',
    start_line = 9,
    end_line = 11,
    cursor_line = 10,
    lines = { 'local a', 'local b', 'local c' },
  }, 'why?')
  contains(prompt, 'File: a.lua (filetype: lua)')
  contains(prompt, '```lua\n  9| local a\n>10| local b\n 11| local c\n```')
  contains(prompt, 'Question: why?')
end)

test('build_prompt uses a longer fence when the code has one', function()
  local prompt = require('opencode-peek.context').build_prompt({
    bufnr = 0,
    root = '/x',
    path = 'README.md',
    filetype = 'markdown',
    start_line = 1,
    end_line = 1,
    lines = { '```lua' },
  }, 'q')
  contains(prompt, '````markdown\n 1| ```lua\n````')
end)

-- backend ------------------------------------------------------------------

test('parser joins text parts and reports tool use', function()
  local p = require('opencode-peek.backend').new_parser()
  eq(nil, p.feed('{"type":"text","sessionID":"s1","part":{"id":"a","text":"first"}}'))
  eq('shell: ls', p.feed('{"type":"tool_use","part":{"tool":"shell","state":{"input":{"command":"ls"}}}}'))
  p.feed('not json')
  p.feed('{"type":"text","part":{"id":"b","text":"second"}}')
  local err, result = p.finish()
  eq(nil, err)
  eq({ text = 'first\n\nsecond', session_id = 's1' }, result)
end)

test('build_cmd passes agent, model and session, but not the prompt', function()
  require('opencode-peek').setup({ cmd = 'oc', agent = 'plan', model = 'p/m', extra_args = { '--thinking' } })
  local cmd = require('opencode-peek.backend').build_cmd({ prompt = '-x', session_id = 'ses_1', cwd = '.' })
  eq({
    'oc', 'run', '--format', 'json', '--archived', '--agent', 'plan',
    '--model', 'p/m', '--session', 'ses_1', '--thinking',
  }, cmd)
end)

test('setup rejects a fractional context_lines and an empty model', function()
  local config = require('opencode-peek.config')
  eq(false, (pcall(config.setup, { context_lines = 1.5 })))
  eq(false, (pcall(config.setup, { model = '' })))
end)

test('parser makes a readable message from any error event', function()
  local p = require('opencode-peek.backend').new_parser()
  p.feed('{"type":"error","error":{}}')
  eq('opencode reported an error', (p.finish()))
end)

local function run_backend(mode)
  vim.env.FAKE_MODE = mode
  local got
  local handle = require('opencode-peek.backend').ask({
    prompt = 'q',
    cwd = root,
    on_done = function(err, result)
      got = { err = err, result = result }
    end,
  })
  return handle, function()
    wait_for(function()
      return got ~= nil
    end, 'on_done')
    return got
  end
end

test('ask sends the prompt on stdin and returns the answer and session', function()
  local _, wait = run_backend('ok')
  local got = wait()
  eq(nil, got.err)
  eq({ text = 'Line one.\nLine two.', session_id = 'ses_fake' }, got.result)
  eq('q', read_prompt())
end)

test('ask times out', function()
  require('opencode-peek').setup({ cmd = fake, timeout_ms = 200 })
  local _, wait = run_backend('slow')
  eq('timed out after 200 ms', wait().err)
end)

test('ask reports error events', function()
  local _, wait = run_backend('error')
  eq('Agent not found', wait().err)
end)

test('ask reports stderr when opencode fails', function()
  local _, wait = run_backend('crash')
  eq('boom', wait().err)
end)

test('ask can be cancelled', function()
  local handle, wait = run_backend('slow')
  handle.cancel()
  eq('cancelled', wait().err)
end)

test('ask reports a missing executable', function()
  require('opencode-peek').setup({ cmd = '/nonexistent/opencode' })
  local _, wait = run_backend('ok')
  contains(wait().err, 'failed to start opencode')
end)

-- end to end ---------------------------------------------------------------

local marker_ns = vim.api.nvim_create_namespace('opencode-peek-marker')

---Text of the virtual lines in the code buffer, by 1-based line.
local function markers()
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(code_buf, marker_ns, 0, -1, { details = true })) do
    local chunks = {}
    for _, c in ipairs((m[4].virt_lines or {})[1] or {}) do
      table.insert(chunks, c[1])
    end
    out[m[2] + 1] = table.concat(chunks)
  end
  return out
end

local function wait_marker(lnum, pattern)
  wait_for(function()
    return (markers()[lnum] or ''):find(pattern) ~= nil
  end, ('marker on line %d matching %q (have %s)'):format(lnum, pattern, vim.inspect(markers())))
end

test('asking leaves a one-line marker and keeps the focus', function()
  set_buffer({ 'local x = 1', '  print(x)' }, 'lua')
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  local win = vim.api.nvim_get_current_win()
  vim.cmd('OpencodePeek what is x?')
  eq(win, vim.api.nvim_get_current_win(), 'focus stays in the code')
  eq(nil, peek_win(), 'no window while waiting')
  wait_marker(2, '^  ✓ opencode: what is x%?$')

  local prompt = read_prompt()
  contains(prompt, 'Question: what is x?')
  contains(prompt, 'local x = 1')
end)

test(':OpencodePeek on a marked line opens the conversation', function()
  set_buffer({ 'a', 'b' })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd('OpencodePeek q')
  wait_marker(1, '✓')
  vim.cmd('OpencodePeek')
  local win = peek_win()
  eq(win, vim.api.nvim_get_current_win(), 'conversation window is focused')
  contains(peek_text(), '**Q:** q\n\nLine one.\nLine two.')

  vim.cmd('wincmd p')
  wait_for(function()
    return peek_win() == nil
  end, 'window to close on leave')
  wait_marker(1, '✓') -- the marker stays
end)

test(':OpencodePeek on an unmarked line asks', function()
  set_buffer({ 'a', 'b' })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd('OpencodePeek q')
  local ui = require('opencode-peek.ui')
  local input, asked = ui.input, nil
  ui.input = function(opts)
    asked = opts.title
  end
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd('OpencodePeek')
  ui.input = input
  eq('Ask opencode', asked)
end)

test('the marker follows its line when lines are added above', function()
  set_buffer({ 'a', 'b', 'c' })
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd('OpencodePeek q')
  wait_marker(3, '✓')
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'new1', 'new2' })
  wait_marker(5, '✓')
  vim.api.nvim_win_set_cursor(0, { 5, 0 })
  eq(true, require('opencode-peek').open())
end)

test(':OpencodePeek with a range sends only those lines and marks the last one', function()
  set_buffer({ 'one', 'two', 'three' })
  vim.cmd('2,3OpencodePeek q')
  wait_marker(3, '✓')
  local prompt = read_prompt()
  contains(prompt, 'Selected lines 2-3:')
  eq(nil, prompt:find('1| one', 1, true))
end)

test('a follow-up question continues the session', function()
  set_buffer({ 'x' })
  vim.cmd('OpencodePeek first')
  wait_marker(1, '✓')
  vim.cmd('OpencodePeek')

  local ui = require('opencode-peek.ui')
  local input = ui.input
  ui.input = function(opts, on_submit)
    opts.on_close()
    on_submit('second')
  end
  vim.api.nvim_feedkeys('i', 'x', false)
  ui.input = input
  wait_for(function()
    local _, n = peek_text():gsub('Line one%.', '')
    return n == 2
  end, 'second answer')

  contains(table.concat(read_args(), ' '), '--session ses_fake')
  eq('second', read_prompt())
  contains(peek_text(), '---\n\n**Q:** second')
  wait_marker(1, 'opencode: first %(%+1%)$')
end)

test('errors are marked and shown', function()
  vim.env.FAKE_MODE = 'error'
  set_buffer({ 'x' })
  vim.cmd('OpencodePeek q')
  wait_marker(1, '✗')
  vim.cmd('OpencodePeek')
  contains(peek_text(), 'Agent not found')
end)

test('the request keeps running while the window is closed, and <C-c> cancels it', function()
  vim.env.FAKE_MODE = 'slow'
  set_buffer({ 'x' })
  vim.cmd('OpencodePeek q')
  wait_marker(1, '⠋')
  vim.cmd('OpencodePeek')
  contains(peek_text(), 'thinking')
  vim.api.nvim_feedkeys('q', 'x', false)
  eq(nil, peek_win())
  vim.cmd('OpencodePeek')
  -- feedkeys() would turn <C-c> into an interrupt, so call the mapping.
  vim.fn.maparg('<C-c>', 'n', false, true).callback()
  wait_marker(1, '^%- ')
  contains(peek_text(), 'cancelled')
end)

test('D and :OpencodePeekClear remove questions', function()
  set_buffer({ 'a', 'b' })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd('OpencodePeek q1')
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd('OpencodePeek q2')
  wait_marker(2, '✓')
  vim.cmd('OpencodePeek')
  vim.api.nvim_feedkeys('D', 'x', false)
  eq(nil, peek_win())
  eq(nil, markers()[2])
  vim.cmd('OpencodePeekClear')
  eq({}, markers())
end)

test('the answer pops up unfocused when the cursor has not moved, and moving closes it', function()
  set_buffer({ 'a', 'b' })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local win = vim.api.nvim_get_current_win()
  vim.cmd('OpencodePeek q')
  wait_for(function()
    return peek_win() ~= nil
  end, 'answer to pop up')
  eq(win, vim.api.nvim_get_current_win(), 'focus stays in the code')
  contains(peek_text(), 'Line two.')

  vim.cmd('normal! j')
  vim.api.nvim_exec_autocmds('CursorMoved', { buffer = code_buf })
  wait_for(function()
    return peek_win() == nil
  end, 'pop-up to close on cursor move')
end)

test('the answer does not pop up when the cursor moved', function()
  set_buffer({ 'a', 'b' })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd('OpencodePeek q')
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  wait_marker(1, '✓')
  vim.wait(50)
  eq(nil, peek_win())
end)

test('auto_open = false keeps only the marker', function()
  require('opencode-peek').setup({ cmd = fake, auto_open = false })
  set_buffer({ 'a' })
  vim.cmd('OpencodePeek q')
  wait_marker(1, '✓')
  vim.wait(50)
  eq(nil, peek_win())
end)

test(':OpencodePeek inside the conversation window closes it', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeek q')
  wait_marker(1, '✓')
  vim.cmd('OpencodePeek')
  eq(peek_win(), vim.api.nvim_get_current_win())
  vim.cmd('OpencodePeek')
  eq(nil, peek_win())
  eq(1, #vim.tbl_keys(markers()))
end)

test('a follow-up after a request that never started sends the code again', function()
  require('opencode-peek').setup({ cmd = '/nonexistent/opencode' })
  set_buffer({ 'local secret_code = 1' })
  vim.cmd('OpencodePeek first')
  wait_marker(1, '✗')
  require('opencode-peek').setup({ cmd = fake })
  vim.cmd('OpencodePeek')
  local ui = require('opencode-peek.ui')
  local input = ui.input
  ui.input = function(opts, on_submit)
    opts.on_close()
    on_submit('second')
  end
  vim.api.nvim_feedkeys('i', 'x', false)
  ui.input = input
  wait_marker(1, '✓')
  local prompt = read_prompt()
  contains(prompt, 'local secret_code = 1')
  contains(prompt, 'Question: second')
  eq(nil, table.concat(read_args(), ' '):find('--session', 1, true))
end)

test('unloading the buffer drops its questions', function()
  vim.env.FAKE_MODE = 'slow'
  set_buffer({ 'a' })
  vim.bo.bufhidden = 'hide'
  vim.cmd('OpencodePeek old question')
  wait_marker(1, 'old question')
  local buf = code_buf
  vim.cmd('enew | bunload! ' .. buf)
  vim.cmd('buffer ' .. buf)
  set_buffer({ 'a' })
  vim.env.FAKE_MODE = nil
  vim.cmd('OpencodePeek new question')
  wait_marker(1, '✓ opencode: new question$')
  vim.wait(300) -- the old thread's spinner would redraw within 100 ms
  eq('✓ opencode: new question', markers()[1])
end)

test('deleting the line hides its question, undo brings it back', function()
  set_buffer({ 'a', 'b', 'c' })
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd('OpencodePeek q')
  wait_marker(2, '✓')
  vim.cmd('normal! j')
  vim.cmd('2delete')
  vim.wait(50)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  eq(false, require('opencode-peek').open())
  vim.cmd('silent undo')
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  eq(true, require('opencode-peek').open())
end)

-- side panel ---------------------------------------------------------------

local function panel_win()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative == '' and vim.bo[vim.api.nvim_win_get_buf(w)].filetype == 'opencode-peek' then
      return w
    end
  end
end

local function panel_text()
  local w = panel_win()
  return w and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), '\n') or ''
end

test('setup validates layout and panel_width', function()
  local config = require('opencode-peek.config')
  for _, ui in ipairs({ { layout = 'side' }, { panel_width = 0 }, { panel_width = 1.5 }, { panel_width = -1 } }) do
    local ok, err = pcall(config.setup, { ui = ui })
    eq(false, ok, vim.inspect(ui))
    contains(err, next(ui))
  end
  config.setup({ ui = { panel_width = 40 } })
  config.setup({ ui = { panel_width = 0.25 } })
end)

test(':OpencodePeekPanel toggles a 30% panel at the right without taking focus', function()
  set_buffer({ 'a' })
  local code_win = vim.api.nvim_get_current_win()
  vim.cmd('OpencodePeekPanel')
  local w = panel_win()
  assert(w, 'panel is open')
  eq(code_win, vim.api.nvim_get_current_win())
  eq(math.floor(vim.o.columns * 0.3 + 0.5), vim.api.nvim_win_get_width(w))
  eq(vim.o.columns, vim.fn.win_screenpos(w)[2] + vim.api.nvim_win_get_width(w) - 1)
  contains(panel_text(), 'No question here')
  vim.cmd('OpencodePeekPanel')
  eq(nil, panel_win())
end)

test('panel_width accepts columns', function()
  require('opencode-peek').setup({ cmd = fake, ui = { panel_width = 33 } })
  set_buffer({ 'a' })
  vim.cmd('OpencodePeekPanel')
  eq(33, vim.api.nvim_win_get_width(panel_win()))
end)

test("layout = 'panel' shows the answer in the panel and keeps the focus", function()
  require('opencode-peek').setup({ cmd = fake, timeout_ms = 5000, ui = { layout = 'panel' } })
  set_buffer({ 'a', 'b' })
  local code_win = vim.api.nvim_get_current_win()
  vim.cmd('OpencodePeek what is a')
  assert(panel_win(), 'panel opened on ask')
  eq(code_win, vim.api.nvim_get_current_win())
  wait_for(function()
    return panel_text():find('Line two.', 1, true) ~= nil
  end, 'answer in the panel')
  contains(panel_text(), '**Q:** what is a')
  vim.cmd('normal! j') -- moving does not close the panel
  assert(panel_win(), 'panel stays open')
  -- No float pops up next to the panel.
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    eq('', vim.api.nvim_win_get_config(w).relative)
  end
end)

test('the panel follows the cursor to other questions and keeps the last one elsewhere', function()
  set_buffer({ 'a', 'b', 'c' })
  vim.cmd('OpencodePeek first')
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd('OpencodePeek second')
  wait_marker(3, '✓')
  wait_marker(1, '✓')
  vim.cmd('OpencodePeekPanel')
  contains(panel_text(), '**Q:** second')
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  contains(panel_text(), '**Q:** first')
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  contains(panel_text(), '**Q:** first')
end)

test('with the panel open, the key asks on any line; in the panel it goes back to the code', function()
  set_buffer({ 'a' })
  local code_win = vim.api.nvim_get_current_win()
  vim.cmd('OpencodePeek q1')
  wait_marker(1, '✓')
  vim.cmd('OpencodePeekPanel')
  vim.cmd('OpencodePeek') -- on the line that has a question
  eq('Ask opencode', vim.trim(vim.api.nvim_win_get_config(0).title[1][1]))
  vim.cmd('stopinsert | close')
  vim.api.nvim_set_current_win(code_win)
  vim.api.nvim_set_current_win(panel_win())
  vim.cmd('OpencodePeek')
  eq(code_win, vim.api.nvim_get_current_win())
  assert(panel_win(), 'panel stays open')
end)

test('open() focuses the panel; q closes it, D empties it', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeek q1')
  wait_marker(1, '✓')
  vim.cmd('OpencodePeekPanel')
  eq(true, require('opencode-peek').open())
  eq(panel_win(), vim.api.nvim_get_current_win())
  vim.fn.maparg('D', 'n', false, true).callback()
  contains(panel_text(), 'No question here')
  eq({}, markers())
  vim.fn.maparg('q', 'n', false, true).callback()
  eq(nil, panel_win())
end)

test('a follow-up from the panel continues the session', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeek q1')
  wait_marker(1, '✓')
  vim.cmd('OpencodePeekPanel')
  require('opencode-peek').open()
  vim.fn.maparg('i', 'n', false, true).callback()
  vim.api.nvim_set_current_line('q2')
  vim.cmd('stopinsert')
  vim.fn.maparg('<CR>', 'n', false, true).callback()
  wait_for(function()
    return select(2, panel_text():gsub('Line two%.', '')) == 2
  end, 'second answer in the panel')
  contains(panel_text(), '**Q:** q2')
  contains(table.concat(read_args(), ' '), '--session ses_fake')
end)

test(':q in the panel closes it cleanly; it can be opened again', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeekPanel')
  vim.api.nvim_set_current_win(panel_win())
  vim.cmd('quit')
  eq(nil, panel_win())
  vim.cmd('OpencodePeekPanel')
  assert(panel_win(), 'panel reopened')
end)

local function count_panels()
  local n = 0
  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
      if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == 'opencode-peek' then
        n = n + 1
      end
    end
  end
  return n
end

test('closing the code window does not leave the panel alone', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeekPanel')
  vim.cmd('close')
  vim.wait(50)
  eq(1, #vim.api.nvim_list_wins())
  eq(0, count_panels())
  eq(false, vim.wo.winfixbuf)
  eq(false, vim.wo.winfixwidth)
  eq('', vim.wo.winbar)
  vim.cmd('OpencodePeekPanel')
  eq(1, count_panels())
end)

test(':only in the panel leaves an ordinary window', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeekPanel')
  vim.api.nvim_set_current_win(panel_win())
  vim.cmd('only')
  vim.wait(50)
  eq(0, count_panels())
  vim.cmd('enew') -- no E1513 (winfixbuf)
end)

test(':q in the last code window closes the panel first', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeekPanel')
  vim.api.nvim_exec_autocmds('QuitPre', {})
  eq(0, count_panels())
  eq(1, #vim.api.nvim_list_wins())
end)

test('the panel belongs to one tab page', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeekPanel')
  vim.cmd('tabnew')
  set_buffer({ 'b' })
  local tab2 = vim.api.nvim_get_current_tabpage()
  -- Asking in another tab page uses the float, not the hidden panel.
  vim.cmd('OpencodePeek q')
  wait_marker(1, '✓')
  eq(true, require('opencode-peek').open())
  eq(tab2, vim.api.nvim_get_current_tabpage())
  assert(vim.api.nvim_win_get_config(0).relative ~= '', 'opened in a float')
  -- Closing the float with the key leaves the panel in the other tab page alone.
  vim.cmd('OpencodePeek')
  eq('', vim.api.nvim_win_get_config(0).relative)
  eq(1, count_panels())
  -- Toggling moves the panel here.
  vim.cmd('OpencodePeekPanel')
  eq(1, count_panels())
  assert(panel_win(), 'panel in this tab page')
  contains(panel_text(), '**Q:** q')
  vim.cmd('tabonly')
end)

test('a panel closed without autocommands is forgotten', function()
  set_buffer({ 'a' })
  vim.cmd('OpencodePeekPanel')
  vim.api.nvim_set_current_win(panel_win())
  vim.cmd('noautocmd quit')
  vim.cmd('OpencodePeekPanel')
  eq(1, count_panels())
end)

io.write(('\n%d tests, %d failures\n'):format(count, failures))
os.exit(failures == 0 and 0 or 1)
