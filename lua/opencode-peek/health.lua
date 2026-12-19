local M = {}

function M.check()
  local health = vim.health
  local config = require('opencode-peek.config')

  health.start('opencode-peek')

  if vim.fn.has('nvim-0.10') == 1 then
    health.ok('Neovim ' .. tostring(vim.version()))
  else
    health.error('Neovim 0.10 or later is required')
  end

  local cmd = config.options.cmd
  if vim.fn.executable(cmd) ~= 1 then
    health.error(('`%s` is not executable'):format(cmd), { 'Install opencode, or set `cmd` in setup()' })
  else
    local ok, out = pcall(function()
      return vim.system({ cmd, '--version' }, { text = true }):wait(5000)
    end)
    if ok and out.code == 0 then
      health.ok(('%s %s'):format(cmd, vim.trim(out.stdout or '')))
    else
      health.warn(('`%s --version` failed'):format(cmd))
    end
  end

  health.info(('agent: %s, model: %s'):format(config.options.agent, config.options.model or '(opencode default)'))

  local unknown = config.unknown_keys(config.user_opts)
  if #unknown > 0 then
    health.warn('Unknown options in setup(): ' .. table.concat(unknown, ', '))
  else
    health.ok('Configuration is valid')
  end
end

return M
