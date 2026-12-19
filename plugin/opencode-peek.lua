if vim.g.loaded_opencode_peek then
  return
end
vim.g.loaded_opencode_peek = true

vim.api.nvim_create_user_command('OpencodePeek', function(cmd)
  local peek = require('opencode-peek')
  if cmd.args == '' and cmd.range == 0 then
    return peek.peek()
  end
  peek.ask({
    question = cmd.args ~= '' and cmd.args or nil,
    range = cmd.range > 0 and { cmd.line1, cmd.line2 } or nil,
  })
end, {
  nargs = '*',
  range = true,
  desc = 'Open the answer on the cursor line, or ask opencode about the code',
})

vim.api.nvim_create_user_command('OpencodePeekClear', function()
  require('opencode-peek').clear()
end, { desc = 'Remove all opencode questions in the current buffer' })

vim.api.nvim_create_user_command('OpencodePeekPanel', function()
  require('opencode-peek').toggle_panel()
end, { desc = 'Toggle the opencode side panel' })

vim.keymap.set('n', '<Plug>(opencode-peek)', '<Cmd>OpencodePeek<CR>', {
  desc = 'Open the answer on the cursor line, or ask opencode about the code',
})
-- `:` in Visual mode inserts the '<,'> range.
vim.keymap.set('x', '<Plug>(opencode-peek)', ':OpencodePeek<CR>', {
  silent = true,
  desc = 'Ask opencode about the selected lines',
})
vim.keymap.set('n', '<Plug>(opencode-peek-panel)', '<Cmd>OpencodePeekPanel<CR>', {
  desc = 'Toggle the opencode side panel',
})
