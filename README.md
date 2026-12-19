# opencode-peek.nvim

Ask [opencode](https://opencode.ai) quick questions about your code, without leaving the buffer.

Put the cursor on some code (or select a few lines) and type a question. You keep
editing while opencode thinks; a single virtual line under that code shows the question:

```
local function fence_for(lines)
✓ opencode: what does this return?
  local longest = 0
```

Press the same key on that line to open the question and its answer in a floating window,
and ask follow-up questions there; they continue the same opencode session.

- Pure Lua, no dependencies
- Uses opencode's read-only `plan` agent by default, so it answers questions rather than editing files
- Sends the file path and the surrounding lines, so opencode can read more of the project when it needs to

## Requirements

- Neovim 0.10 or later
- [opencode](https://opencode.ai) 2.x on your `PATH`, logged in to a provider

## Installation

With [vim.pack](https://neovim.io/doc/user/pack.html) (Neovim 0.12+):

```lua
vim.pack.add({ 'https://github.com/fuyuz/opencode-peek.nvim' })
```

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ 'fuyuz/opencode-peek.nvim' }
```

The plugin works without calling `setup()`. It creates no keymaps by default; map
`<Plug>(opencode-peek)` to a key you like:

```lua
vim.keymap.set({ 'n', 'x' }, '<leader>oq', '<Plug>(opencode-peek)')
```

## Usage

| Command                    | What it does                                                         |
| -------------------------- | -------------------------------------------------------------------- |
| `:OpencodePeek`            | On a line with a question: open it. Otherwise: ask about the lines around the cursor |
| `:'<,'>OpencodePeek`       | Ask about the selected lines                                         |
| `:OpencodePeek {question}` | Ask without the input prompt                                         |
| `:OpencodePeekClear`       | Remove all questions in the current buffer                           |

In the question prompt, `<CR>` sends and `<Esc>` cancels.

After you ask, the focus stays in your code. The virtual line under the code shows the
state of the question: a spinner while opencode works, then `✓` (answered), `✗` (failed)
or `-` (cancelled). It moves with the code when you edit above it. Questions run in the
background, so you can ask several in different places at once.

In the answer window, which closes when you leave it:

| Key          | Action                                        |
| ------------ | --------------------------------------------- |
| `i`          | Ask a follow-up question                      |
| `<C-c>`      | Cancel the running request                    |
| `D`          | Delete the question, its answer and its line  |
| `q`, `<Esc>` | Close the window (the question stays)         |

The answer is rendered as Markdown (with Tree-sitter when the `markdown` parser is available).

From Lua:

```lua
local peek = require('opencode-peek')
peek.peek()                                         -- open the question on this line, or ask one
peek.ask()                                          -- always ask a new question
peek.ask({ question = 'Why is this nil?' })
peek.ask({ range = { 10, 20 }, question = 'What does this do?' })
peek.open()                                         -- open the question on this line; false if none
peek.close()                                        -- close the answer window
peek.clear()                                        -- remove all questions in the current buffer
```

## Configuration

Defaults:

```lua
require('opencode-peek').setup({
  cmd = 'opencode',      -- opencode executable
  agent = 'plan',        -- opencode agent that answers
  model = nil,           -- 'provider/model'; nil uses opencode's default
  context_lines = 20,    -- lines above and below the cursor sent when nothing is selected
  timeout_ms = 120000,   -- give up after this long
  extra_args = {},       -- extra arguments for `opencode run`
  ui = {
    border = 'rounded',
    max_width = 80,
    max_height = 20,
    input_width = 60,
  },
})
```

Run `:checkhealth opencode-peek` to check that opencode is found and the options are valid.

## How it works

Each question runs

```
opencode run --format json --archived --agent plan [--session <id>] -- <prompt>
```

in the project root (the nearest `.git` directory, or the current directory). The first
prompt contains the file path, its filetype, and the numbered lines; follow-up questions
pass the same `--session`. Sessions are created archived, so they stay out of opencode's
session list.

The `plan` agent cannot edit files, but it can run shell commands (for example to `grep`
the project), following your opencode permission settings. To restrict it further, define
your own agent in opencode's config and set `agent` to its name.

## Development

```sh
make test
```

The tests use a fake `opencode` script, so they need neither network access nor an
opencode login.

## License

[MIT](LICENSE)
