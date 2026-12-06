# 📘 `ipynb.nvim`

A modal Jupyter notebook editor for Neovim.

> [!IMPORTANT]
> `ipynb.nvim` is currently in **alpha**. There *will* be bugs!

<img width="752" height="517" alt="Screenshot From 2026-01-17 01-28-38" src="https://github.com/user-attachments/assets/6784bcce-ab98-4f5a-9383-567e252276bc" />

## ✨ Features

- Edit `.ipynb` files as actual notebooks with isolated cell buffers
- Cell outputs render inline as virtual lines (open in float to copy)
- Inline image rendering (PNG, JPEG, SVG, etc.)
- LaTeX rendered as images: outputs (SymPy, `IPython.display.Math`) and math in markdown cells (`$$` blocks and inline `$…$`)
- Variable inspector with auto-hover (uses Jupyter inspect protocol)
- Partial language server support (diagnostics, completion, go to definition, rename)
- Multi-language support (Python, Julia, R, and more)
- Treesitter highlighting with dynamic language injection

## 🧩 How It Works

The plugin uses a modal editing approach:

- **Notebook mode**: for navigating and managing cells
- **Cell mode**: for editing cell content in an isolated buffer

Under the hood, the notebook is rendered into a single buffer for display. Entering Cell mode opens an isolated buffer for just the active cell, and edits sync back to the notebook buffer. In parallel, all code cells are mirrored into a shared “shadow” buffer that LSP requests are proxied through. This design aims to preserve the feel of Jupyter notebooks.

## ⚡️ Requirements

- Neovim 0.10+
- [nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter)
- Python 3.x with `jupyter_client` (for kernel execution)

***Optional (but highly recommended):***

- [nvim-lspconfig](https://github.com/neovim/nvim-lspconfig) for LSP support (completion, diagnostics, etc.)
- [nvim-web-devicons](https://github.com/nvim-tree/nvim-web-devicons) for language icons in cell borders
- [snacks.nvim](https://github.com/folke/snacks.nvim) for inline image rendering
  - a terminal that fully supports the kitty graphics protocol (e.g., kitty, Ghostty)
  - ImageMagick required to display non-PNG image formats
- TeX Live and librsvg to render LaTeX as images (see [LaTeX Rendering](#-latex-rendering)); without them LaTeX shows as text

Run `:checkhealth ipynb` to verify your setup.

## 📦 Installation

### lazy.nvim

```lua
{
  "ajbucci/ipynb.nvim",
  dependencies = {
    "nvim-treesitter/nvim-treesitter",
    "neovim/nvim-lspconfig",
    -- "nvim-tree/nvim-web-devicons", -- optional, for language icons
    -- "folke/snacks.nvim", -- optional, for inline images
  },
  opts = {},
}
```

The treesitter parser is automatically compiled on first load.

### Manual

1. Add the plugin to your runtime path
2. Call `require("ipynb").setup()` (parser auto-compiles on first load)

## 🚀 Usage

### 1. Open a notebook

  ```sh
  nvim notebook.ipynb
  ```

  ```vim
  " or from in neovim:
  :e notebook.ipynb
  " or
  :NotebookCreate notebook.ipynb 
  ```

### 2. Edit a cell

- Place your cursor anywhere on a cell (you can quickly navigate using `]]` (next) and `[[` (previous), though any vim motions will work)
- Press `i` (Insert) or `<CR>` (Normal) to enter Cell mode for the current cell
- Press `<Esc>` to exit Cell mode and return to Notebook mode

### 3. Start a kernel

- Start a Jupyter kernel with `:NotebookKernelStart` (default keymap: `<leader>ks`)

### 4. Execute a cell

- Execute a cell with `:NotebookExecuteCell` (default keymap: `<leader>kx`)

### 5. View outputs

- Outputs render inline as virtual lines below the cell
- Use `:NotebookOutput` (default keymap: `<leader>ko`) to open the output in a floating window for easy copying

### 6. Inspect variables

- Place your cursor on a variable and inspect it using `:NotebookInspect` (default keymap: `<leader>kh`)
- Inspect all variables in cell using `:NotebookInspectCell` (default keymap: `<leader>kv`)

## 📝 Persistent Markdown Rendering

Markdown cells receive Tree-sitter highlighting out of the box, and their math
is rendered as images in Notebook mode (see [LaTeX Rendering](#-latex-rendering)):
`$$ … $$` blocks on their own lines as display math, and `$…$` within a line as
one-row inline math. A cell shows its source again while you edit it. To render
headings, links, lists, and tables persistently, use a Markdown renderer that
supports injected Tree-sitter languages and configure it to attach to the
`ipynb` filetype.

For [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim)
with lazy.nvim:

```lua
{
  "MeanderingProgrammer/render-markdown.nvim",
  ft = { "markdown", "ipynb" },
  opts = {
    overrides = {
      filetype = {
        ipynb = {
          -- Optional: keep the cursor line rendered in the notebook facade.
          anti_conceal = { enabled = false },
        },
      },
    },
  },
}
```

If your plugin manager does not provide filetype configuration to
render-markdown.nvim, set its attachment list explicitly:

```lua
require("render-markdown").setup({
  file_types = { "markdown", "ipynb" },
})
```

If a distribution already configures render-markdown.nvim, extend its existing
plugin specification instead of calling `setup()` a second time. LaTeX
rendering also requires render-markdown.nvim's optional LaTeX dependencies.
When a renderer also draws LaTeX in `ipynb` buffers, math gets rendered
twice: turn its LaTeX off for `ipynb` (for render-markdown.nvim,
`latex = { enabled = false }` in the `ipynb` override above) or set
`latex.enabled = false` in ipynb.nvim.

For [markview.nvim](https://github.com/OXY2DEV/markview.nvim), add `ipynb` to
`preview.filetypes` while retaining its defaults.

The notebook buffer must remain `filetype=ipynb`. Changing it to `markdown` or
`ipynb.markdown` disables the parser that identifies cell boundaries and
provides the Markdown injections.

## 🧮 LaTeX Rendering

LaTeX outputs and math in markdown cells render as images through the same
path as image outputs, so they need snacks.nvim and a kitty graphics terminal,
plus:

- `latex` and `dvisvgm`, with the LaTeX packages `amsmath`, `amsfonts`,
  `mathtools`, `xcolor` and `preview` (all part of TeX Live)
- `rsvg-convert` (from librsvg)

| Platform | Install |
|---|---|
| macOS | `brew install --cask mactex-no-gui && brew install librsvg` |
| macOS (smaller) | `brew install --cask basictex && brew install librsvg`, then `sudo tlmgr install dvisvgm preview mathtools xcolor` |
| Debian / Ubuntu | `sudo apt install texlive-latex-recommended preview-latex-style dvisvgm librsvg2-bin` |
| Fedora | `sudo dnf install texlive-scheme-basic texlive-amsmath texlive-mathtools texlive-xcolor texlive-preview texlive-dvisvgm librsvg2-tools` |
| Arch | `sudo pacman -S texlive-latexextra dvisvgm librsvg` |

`:checkhealth ipynb` reports missing programs, and ipynb.nvim warns once when
it has LaTeX to render but cannot. To render LaTeX as text on purpose, set
`latex = { enabled = false }`.

## 🐍 Python Environment *(for Jupyter kernels)*

When starting a kernel, the plugin looks for Python in this order:

1. **Path argument** passed to `:NotebookKernelStart`
2. **`kernel.python_path`** in config
3. **Virtual environment** found by walking up from the notebook's directory, checking for `.venv`, `venv`, `.virtualenv`, or `env`
4. **System Python** (`python3` or `python` in PATH)

```vim
" Use a specific Python for this session
:NotebookKernelStart /path/to/venv/bin/python

" Or configure a default in setup
```

```lua
require("ipynb").setup({
  kernel = {
    python_path = "/path/to/your/venv/bin/python",
  },
})
```

## 🗂️ Multi-Language Support

> [!WARNING]
> `R.nvim` is unsupported! Please disable it when using this plugin.

The plugin reads the language from notebook metadata and automatically configures:

- **Syntax highlighting** via tree-sitter language injection
- **LSP** by setting the shadow buffer's filetype (triggers your LSP config)
- **Kernel execution** via `jupyter_client` (supports any installed Jupyter kernel)
- **Blocking `input()` support** via floating prompt UI (`getpass` uses secure masked fallback)

The default language when creating a new notebook is Python. You can specify a kernel when creating:

```vim
:NotebookCreate mynotebook julia-1.10
:NotebookCreate analysis ir          " R kernel
```

Or change an existing notebook's kernel with `:NotebookSetKernel`:

```vim
:NotebookSetKernel julia-1.12
:NotebookSetKernel ir           " R kernel
:NotebookSetKernel python3
```

This updates the notebook metadata and re-attaches the appropriate LSP.

**Requirements per language:**

- Install the Jupyter kernel (e.g., `IJulia` for Julia, `IRkernel` for R)
- Install an LSP server (e.g., `julials`, `r_language_server`)
- Configure the LSP in your Neovim setup

## ⚙️ Configuration

`ipynb.nvim` is highly configurable. Expand to see the default configuration below.

<details><summary>Default Options</summary>

<!-- config:start -->
```lua
require("ipynb").setup({
  keymaps = {
    -- Navigation (Notebook mode)
    next_cell = "]]",              -- jump to next cell
    prev_cell = "[[",              -- jump to previous cell
    -- Navigation (both Notebook mode and Cell mode)
    jump_to_cell = "<leader>kj",   -- open cell picker
    -- Cell operations (Notebook mode)
    cut_cell = "dd",               -- cut cell to register
    paste_cell_below = "p",        -- paste cell below
    paste_cell_above = "P",        -- paste cell above
    move_cell_down = "<M-j>",      -- move cell down
    move_cell_up = "<M-k>",        -- move cell up
    -- Cell operations (both Notebook mode and Cell mode)
    add_cell_above = "<leader>ka", -- insert cell above
    add_cell_below = "<leader>kb", -- insert cell below
    make_markdown = "<leader>km",  -- convert to markdown cell
    make_code = "<leader>ky",      -- convert to code cell
    make_raw = "<leader>kr",       -- convert to raw cell
    fold_toggle = "<leader>kf",    -- toggle cell fold
    -- Execution (both Notebook mode and Cell mode)
    execute_cell = "<C-CR>",            -- execute cell, stay
    execute_and_next = "<S-CR>",        -- execute cell, move to next
    execute_and_insert = "<M-CR>",      -- execute cell, insert new below
    execute_all_below = nil,            -- execute current and all below (unmapped)
    menu_execute_cell = "<leader>kx",   -- execute cell (menu, if <C-CR> conflicts)
    menu_execute_and_next = "<leader>kX", -- execute and next (menu, if <S-CR> conflicts)
    -- Output (both Notebook mode and Cell mode)
    open_output = "<leader>ko",      -- open cell output in float (for copying)
    clear_output = "<leader>kc",     -- clear current cell output
    clear_all_outputs = "<leader>kC", -- clear all outputs
    -- Kernel (both Notebook mode and Cell mode)
    interrupt_kernel = "<C-c>",      -- interrupt execution
    kernel_interrupt = "<leader>ki", -- interrupt (menu)
    kernel_restart = "<leader>k0",   -- restart kernel
    kernel_start = "<leader>ks",     -- start kernel
    kernel_shutdown = "<leader>kS",  -- shutdown kernel
    kernel_info = "<leader>kn",      -- show kernel info
    -- Inspector (both Notebook mode and Cell mode)
    variable_inspect = "<leader>kh", -- inspect variable at cursor
    cell_variables = "<leader>kv",   -- show all variables in cell
    toggle_auto_hover = "<leader>kH", -- toggle auto-hover on CursorHold
    -- Note: i, a, I, A, o, O, <CR> enter Cell mode; <Esc> exits Cell mode
    -- Note: u, <C-r> perform global undo/redo across cells in both Notebook mode and Cell mode
    -- Note: <C-j>/<C-k> navigate cells while in Cell mode
    -- Note: LSP commands (go to definition, references, hover, etc.) are proxied
  },
  -- Highlight groups for various notebook elements
  highlights = {
    -- For notebook
    border = "Comment",           -- Cell border
    border_hover = "Special",     -- Cell border when cursor on cell
    border_active = "Number",     -- Cell border when in Cell mode
    exec_count = "Number",        -- Execution count [N]
    output = "Comment",           -- Output text
    math = "IpynbOutput",         -- Rendered LaTeX outputs
    markdown_math = "Normal",     -- Rendered math in markdown cells
    hint = "Comment",             -- Cell action keymap hints
    -- For statusline
    output_error = "DiagnosticError",
    executing = "DiagnosticWarn", -- Executing indicator
    queued = "DiagnosticHint",    -- Queued indicator
  },
  -- Cell border action keymap hints
  border_hints = {
    enabled = true,        -- Show action hints on active cell border
    show_on_hover = true,  -- Show hints in Notebook mode
    show_on_edit = true,   -- Show hints in Cell mode
  },
  kernel = {
    auto_connect = false,  -- Auto-connect to kernel on notebook open
    show_status = true,    -- Show kernel status in statusline
    python_path = nil,     -- Custom Python path (otherwise auto-discovered)
  },
  images = {
    enabled = true,
    cache_dir = vim.fn.stdpath("cache") .. "/ipynb.nvim",
    max_width = nil,   -- nil = window width minus sign/number columns
    max_height = nil,  -- nil = window height minus scrolloff minus 1
  },
  latex = {
    enabled = true,    -- Render LaTeX as images (needs latex, dvisvgm and rsvg-convert)
    scale = 1.15,      -- Size of rendered math relative to the terminal font
  },
  inspector = {
    -- Keymaps while in cell variable inspector float window
    close = { "q", "<Esc>" },   -- Keys to close inspector window
    inspect = { "K", "<CR>" },  -- Keys to inspect variable under cursor
    -- Auto-hover inspect configuration
    auto_hover = {
      enabled = false,  -- Auto-show variable hover on CursorHold
      delay = 500,     -- Milliseconds before showing hover
    },
  },
  -- Cell folding configuration
  folding = {
    hide_output = false,  -- Hide output when folded (includes cell end marker in fold)
  },
  -- LSP formatting configuration -- vim.lsp.buf.format() integration
  format = {
    enabled = true,  -- Wrap vim.lsp.buf.format() to work with notebooks
    -- Each cell is formatted as an individual document
    -- with some formatters adding trailing blank lines.
    -- This option control how many blank lines to keep:
    trailing_blank_lines = 0,  -- # trailing blank lines to keep per cell when formatted
  },
  codeActions = {
    ruff = { ["source.organizeImports"] = "each_cell" },
  },
  -- Shadow buffer location (use "workspace" if LSP needs project/module layout)
  shadow = {
    location = "temp",   -- "temp" (default) or "workspace"
    dir = ".ipynb.nvim", -- subdir used when location = "workspace" (opt-in)
  },
})
```
<!-- config:end -->

</details>

### Notebook code actions

Ruff Organize Imports is the only notebook code action enabled by default. Both modes run across the entire notebook, even when invoked from a cell editor. The mode controls what the language server sees.

- `"each_cell"` presents each code cell separately. Ruff uses this mode to sort imports within each cell.
- `"whole_notebook"` presents all code cells together. Use it when a later cell can affect a fix, such as when checking whether an import is unused.

To enable Ruff quick fixes while keeping the default, add this to your plugin spec.

```lua
opts = {
  codeActions = {
    ruff = { quickfix = "whole_notebook" },
  },
}
```

Entries merge by client name and action kind. Set an existing kind to a different mode to override it, or to `false` to disable it. Under `ruff`, `["source.organizeImports"]` also matches `source.organizeImports.ruff`. All accepted edits form one undo step. [Adding a built-in action](CONTRIBUTING.md#notebook-code-actions)

## ⌨️ Commands

| Command | Description | Config | Default Keymap |
|---------|-------------|--------|---------|
| `:NotebookCreate [path] [kernel]` | Create new notebook | | |
| `:NotebookSave` | Save notebook | | |
| `:NotebookInfo` | Show notebook and cell info | | |
| `:NotebookJumpToCell` | Open cell picker | `jump_to_cell` | `<leader>kj` |
| `:NotebookInsertCellBelow` | Insert cell below | `add_cell_below` | `<leader>kb` |
| `:NotebookInsertCellAbove` | Insert cell above | `add_cell_above` | `<leader>ka` |
| `:NotebookDeleteCell` | Delete current cell | | |
| `:NotebookCutCell` | Cut cell to register | `cut_cell` | `dd` |
| `:NotebookPasteCellBelow` | Paste cell below | `paste_cell_below` | `p` |
| `:NotebookPasteCellAbove` | Paste cell above | `paste_cell_above` | `P` |
| `:NotebookMoveCellUp` | Move cell up | `move_cell_up` | `<M-k>` |
| `:NotebookMoveCellDown` | Move cell down | `move_cell_down` | `<M-j>` |
| `:NotebookToggleCellType` | Toggle code/markdown | | |
| `:NotebookMakeMarkdown` | Convert to markdown | `make_markdown` | `<leader>km` |
| `:NotebookMakeCode` | Convert to code | `make_code` | `<leader>ky` |
| `:NotebookMakeRaw` | Convert to raw | `make_raw` | `<leader>kr` |
| `:NotebookExecuteCell` | Execute cell, stay | `execute_cell` | `<C-CR>` |
| `:NotebookExecuteAndNext` | Execute cell, move next | `execute_and_next` | `<S-CR>` |
| `:NotebookExecuteAllBelow` | Execute current and below | `execute_all_below` | (unmapped) |
| `:NotebookExecuteAll` | Execute all code cells | | |
| `:NotebookOutput` | Open output in float | `open_output` | `<leader>ko` |
| `:NotebookClearOutput` | Clear cell output | `clear_output` | `<leader>kc` |
| `:NotebookClearAllOutputs` | Clear all outputs | `clear_all_outputs` | `<leader>kC` |
| `:NotebookFoldCell` | Toggle cell fold | `fold_toggle` | `<leader>kf` |
| `:NotebookFoldAll` | Fold all cells | | |
| `:NotebookUnfoldAll` | Unfold all cells | | |
| `:NotebookFormatCell` | Format cell via LSP | | |
| `:NotebookFormatAll` | Format all code cells | | |
| `:NotebookKernelStart [path]` | Start kernel | `kernel_start` | `<leader>ks` |
| `:NotebookKernelConnect <file>` | Connect to kernel | | |
| `:NotebookSetKernel <name>` | Set kernelspec | | |
| `:NotebookListKernels` | List available Jupyter kernels | | |
| `:NotebookKernelInterrupt` | Interrupt execution | `interrupt_kernel` | `<C-c>` |
| `:NotebookKernelRestart` | Restart kernel | `kernel_restart` | `<leader>k0` |
| `:NotebookKernelShutdown` | Shutdown kernel | `kernel_shutdown` | `<leader>kS` |
| `:NotebookKernelStatus` | Show kernel status | `kernel_info` | `<leader>kn` |
| `:NotebookInspect` | Inspect variable at cursor | `variable_inspect` | `<leader>kh` |
| `:NotebookInspectCell` | Show all cell variables | `cell_variables` | `<leader>kv` |
| `:NotebookToggleAutoHover` | Toggle auto-hover | `toggle_auto_hover` | `<leader>kH` |

Note: `vim.lsp.buf.format()` is wrapped to work with notebooks automatically.
Disable with `format.enabled = false`.

## 🚥 Statusline

The plugin provides a statusline component showing kernel status. Add it to your statusline (e.g., lualine):

```lua
-- lualine example
require("lualine").setup({
  sections = {
    lualine_x = {
      {
        require("ipynb.kernel").statusline,
        cond = require("ipynb.kernel").statusline_visible,
        color = require("ipynb.kernel").statusline_color,
      },
    },
  },
})
```

Shows language icon (from nvim-web-devicons) + status with theme-aware colors:

- `IDLE` (green, from `DiagnosticOk`)
- `BUSY` (yellow, from `DiagnosticWarn`)
- `DISC` (red, from `DiagnosticError`)

Disable with `kernel.show_status = false` in setup.

## 🩺 Troubleshooting

**Health check**

Run `:checkhealth ipynb` to verify all dependencies are properly configured.

**Parser not found**

The parser should auto-compile on first load. If it fails:

- Ensure nvim-treesitter is installed
- Run `:TSInstall! ipynb` to manually compile

**No LSP**

Ensure you have a language server installed for the notebook's language.
Check `:LspInfo` while in the notebook to see attached clients.

**Python imports unresolved in diagnostics, but code executes**

If you see diagnostics like `Import "numpy" could not be resolved` while notebook execution works:

- LSP and Jupyter kernel are separate processes and may use different Python environments
- Check kernel Python: run `import sys; print(sys.executable)` in a cell
- Configure your Python LSP (`pyright`/`basedpyright`) to use the same interpreter (for example, project `.venv`)
- For notebooks, consider `shadow.location = "workspace"` so LSP runs with project context instead of temp paths

**Kernel won't start**

Check `:NotebookKernelStatus` for the Python path being used.
Ensure `jupyter_client` is installed: `pip install jupyter_client`
For non-Python kernels, ensure the kernel is installed (e.g., IJulia, IRkernel).

**`input()` appears stuck**

The kernel is waiting for stdin. Enter text in the floating prompt and press `<CR>`.
Press `<Esc>` / `<C-c>` to cancel (the plugin interrupts the kernel).

**Images not showing**

Requires snacks.nvim and a terminal which fully supports the kitty graphics protocol (kitty, Ghostty). For tmux, set `allow-passthrough=on`.

**`[Image failed to load]` even when terminal support is true**

If `:lua print(require("snacks").image.supports_terminal())` returns `true` but images still fail:

- Run `:checkhealth snacks` (not just `:checkhealth ipynb`)
- Ensure ImageMagick tools are installed (`magick`/`convert`) for non-PNG conversion

**LaTeX shows as text**

LaTeX outputs and math in markdown cells need `latex`, `dvisvgm` and `rsvg-convert` on your `PATH` (see [LaTeX Rendering](#-latex-rendering) and `:checkhealth ipynb`) as well as working image support. LaTeX that fails to compile keeps its source and shows the LaTeX error next to it. Rendered images are cached under `images.cache_dir`.

## 🗺️ Roadmap

✅ **Working:**

- [x] Read/write .ipynb files
- [x] Cell navigation and editing
- [x] Kernel execution and output capture
- [x] Blocking stdin input prompts (`input()` / `getpass`)
- [x] Inline image rendering
- [x] LaTeX output rendering (`text/latex`)
- [x] Math rendering in markdown cells (`$$` blocks and inline `$…$`)
- [x] Variable inspector (Jupyter inspect protocol, auto-hover)
- [x] Partial LSP support (diagnostics, completion, hover, definition, references, rename, formatting, document symbols, signature help, document highlight, inlay hints)
- [x] Multi-language support (Python, Julia, R, etc.)
- [x] [Notebook code actions](#notebook-code-actions), including Ruff Organize Imports
- [x] Cell folding
- [x] Cell formatting via LSP (`:NotebookFormatCell`, `:NotebookFormatAll`, or `vim.lsp.buf.format()`)
- [x] Health check (`:checkhealth ipynb`)
- [x] Code lens (`textDocument/codeLens`) — server/project dependent (may require `shadow.location = "workspace"`)
- [x] Call hierarchy (`callHierarchy/*`) — requires symbols in a project/module (may require `shadow.location = "workspace"`)
- [x] Type hierarchy (`typeHierarchy/*`) — requires symbols in a project/module (may require `shadow.location = "workspace"`)
- [x] Selection range (`textDocument/selectionRange`) — requires Neovim 0.12+

🚧 **Not Tested (may or may not work):**

- Semantic tokens (`textDocument/semanticTokens`)
- Document links (`textDocument/documentLink`)

🚫 **Not Supported:**

- Notebook code actions outside the allowlist. Fix All is disabled by default.
