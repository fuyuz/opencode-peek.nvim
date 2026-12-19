# opencode-peek.nvim

Ask [opencode](https://opencode.ai) quick questions about your code, without leaving the buffer.

Put the cursor on some code (or select a few lines) and type a question. You keep
editing while opencode thinks; a single virtual line under that code shows the question:

```
local function fence_for(lines)
✓ opencode: what does this return?
  local longest = 0
```

If you are still where you asked when the answer arrives, it pops up below the code, like
an LSP hover: the focus stays in your code and moving the cursor closes it. Press the same
key on the question's line to open it again and step into it, and ask follow-up questions
there; they continue the same opencode session.

Prefer to keep answers in view? Toggle a side panel with `:OpencodePeekPanel`: it shows
the conversation of the question under the cursor and follows you as you move.

- Pure Lua, no dependencies
- Uses opencode's read-only `plan` agent by default, so it answers questions rather than editing files
- Sends the file path and the surrounding lines, so opencode can read more of the project when it needs to

## Requirements

- Neovim 0.11 or later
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
| `:OpencodePeek`            | On a line with a question: open it. Otherwise: ask about the lines around the cursor. In the answer window: close it. In the side panel: go back to the code |
| `:'<,'>OpencodePeek`       | Ask about the selected lines                                         |
| `:OpencodePeek {question}` | Ask without the input prompt                                         |
| `:OpencodePeekClear`       | Remove all questions in the current buffer                           |
| `:OpencodePeekPanel`       | Open or close the side panel                                         |

In the question prompt, `<CR>` sends and `<Esc>` cancels.

After you ask, the focus stays in your code. The virtual line under the code shows the
state of the question: a spinner while opencode works, then `✓` (answered), `✗` (failed)
or `-` (cancelled). It moves with the code when you edit above it, and is hidden while its
line is deleted (undo brings it back). Questions run in the background, so you can ask
several in different places at once. Asking again on a line that already has a question
adds a second one; the newest opens first, and `D` removes it to reach the older one.

When the answer arrives and the cursor has not moved since you asked, the answer pops up
without taking the focus; moving the cursor or entering Insert mode closes it. Set
`auto_open = false` to only update the virtual line.

In the answer window, which closes when you leave it:

| Key          | Action                                        |
| ------------ | --------------------------------------------- |
| `i`          | Ask a follow-up question                      |
| `<C-c>`      | Cancel the running request                    |
| `D`          | Delete the question, its answer and its line  |
| `q`, `<Esc>` | Close the window (the question stays)         |

The answer is rendered as Markdown (with Tree-sitter when the `markdown` parser is available).

### Side panel

`:OpencodePeekPanel` (or `<Plug>(opencode-peek-panel)`) opens a panel at the right edge,
30% of the screen wide, without taking the focus. Running it again closes it.

- It shows the conversation of the question on the cursor line, and switches when you move
  to another question. On other lines it keeps showing the last one.
- While it is open, the `<Plug>(opencode-peek)` key always asks a new question, even on a
  line that has one (the panel already shows that one). New questions and their answers
  appear in the panel instead of popping up.
- Moving the cursor does not close it. Go into it with `<C-w>l`; there `i`, `<C-c>` and `D`
  work as in the answer window, the `<Plug>(opencode-peek)` key goes back to the code, and
  `q` closes the panel.
- It lives in one tab page; toggling it in another tab page moves it there. Quitting the
  last code window (`:q`) closes it too.

Set `ui.layout = 'panel'` to always use the panel: asking a question opens it.

```lua
vim.keymap.set('n', '<leader>op', '<Plug>(opencode-peek-panel)')
```

From Lua:

```lua
local peek = require('opencode-peek')
peek.peek()                                         -- open the question on this line, or ask one
peek.ask()                                          -- ask a new question
peek.ask({ question = 'Why is this nil?' })
peek.ask({ range = { 10, 20 }, question = 'What does this do?' })
peek.open()                                         -- open the question on this line; false if none
peek.close()                                        -- close the answer window and the panel
peek.toggle_panel()                                 -- open or close the side panel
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
  auto_open = true,      -- pop up the answer if the cursor has not moved since asking
  timeout_ms = 120000,   -- give up after this long
  extra_args = {},       -- extra arguments for `opencode run`
  ui = {
    border = 'rounded',
    max_width = 80,
    max_height = 20,
    input_width = 60,
    layout = 'float',    -- 'float' under the line, or 'panel' to always use the side panel
    panel_width = 0.3,   -- side panel width: a fraction of the screen below 1, else columns
  },
})
```

Run `:checkhealth opencode-peek` to check that opencode is found and the options are valid.

## How it works

Each question runs

```
opencode run --format json --archived --agent plan [--session <id>] < prompt
```

in the project root (the nearest `.git` directory, or the current directory), with the
prompt on stdin, so large selections are fine. The first
prompt contains the file path, its filetype, and the numbered lines; follow-up questions
pass the same `--session`. Sessions are created archived, so they stay out of opencode's
session list.

The `plan` agent cannot edit files, but it can run shell commands (for example to `grep`
the project), following your opencode permission settings. To restrict it further, define
your own agent in opencode's config and set `agent` to its name.

Cancelling (or a timeout, or quitting Nvim) stops the `opencode run` process and anything
it started. Whether the model stops generating depends on opencode's server.

## Development

```sh
make test
```

The tests use a fake `opencode` script, so they need neither network access nor an
opencode login.

## License

[MIT](LICENSE)
