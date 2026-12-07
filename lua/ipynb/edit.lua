-- ipynb/edit.lua - Edit float management

local M = {}

---Set lines on facade buffer, suppressing LSP change tracking errors
---LSP change tracking fails because facade isn't registered with the shadow buffer's LSP clients
---@param buf number Facade buffer
---@param start_line number 0-indexed start line
---@param end_line number 0-indexed end line (exclusive)
---@param lines string[] New lines
local function set_facade_lines(buf, start_line, end_line, lines)
  -- Suppress LSP change tracking errors by wrapping in pcall
  -- The error occurs because get_clients returns shadow clients for facade,
  -- but change tracking expects facade to be registered with those clients
  local ok, err = pcall(vim.api.nvim_buf_set_lines, buf, start_line, end_line, false, lines)
  if not ok and err and not err:match('_changetracking') then
    -- Re-raise non-change-tracking errors
    error(err)
  end
end

---Fire LspAttach autocmd for edit buffer so user's keymaps work
---We set client.attached_buffers so buf_is_attached() returns true for keymaps.
---To prevent change tracking errors, we also install a handler to suppress them.
---@param state NotebookState
---@param edit_buf number
function M.fire_lsp_attach(state, edit_buf)
  if not state.shadow_buf or not vim.api.nvim_buf_is_valid(state.shadow_buf) then
    return
  end

  -- Get clients attached to shadow buffer and fire LspAttach for each
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = state.shadow_buf })) do
    -- Mark as attached so buf_is_attached() returns true (needed for keymaps)
    client.attached_buffers[edit_buf] = true

    -- Fire LspAttach autocmd to trigger user's keymap setup (LazyVim/Snacks)
    vim.api.nvim_exec_autocmds('LspAttach', {
      buffer = edit_buf,
      modeline = false,
      data = { client_id = client.id },
    })
  end
end

-- Track edit buffers to suppress change tracking errors
M._edit_buffers = {}

---Mark a buffer as an edit buffer (suppresses change tracking errors)
---@param edit_buf number
function M.register_edit_buffer(edit_buf)
  M._edit_buffers[edit_buf] = true
end

---Unmark a buffer as an edit buffer
---@param edit_buf number
function M.unregister_edit_buffer(edit_buf)
  M._edit_buffers[edit_buf] = nil
end

-- Install change tracking error suppression (called once)
local _changetracking_wrapped = false
local function install_changetracking_wrapper()
  if _changetracking_wrapped then
    return
  end
  _changetracking_wrapped = true

  -- Wrap the on_bytes handler that LSP sets up
  -- We intercept at the point where changes are sent
  local ct = vim.lsp._changetracking
  if ct and ct.send_changes then
    local orig_send_changes = ct.send_changes
    ---@diagnostic disable-next-line: duplicate-set-field
    ct.send_changes = function(bufnr, ...)
      -- Skip change tracking for our edit buffers
      if M._edit_buffers[bufnr] then
        return
      end
      return orig_send_changes(bufnr, ...)
    end
  end
end

-- Install wrapper when module loads
install_changetracking_wrapper()

local EDIT_ZINDEX = 40

---Match wrap-related display options so the overlay mirrors the facade.
---@param parent_win number
---@param win number
local function sync_edit_window_display_options(parent_win, win)
  vim.wo[win].wrap = vim.wo[parent_win].wrap
  vim.wo[win].linebreak = vim.wo[parent_win].linebreak
  vim.wo[win].breakindent = vim.wo[parent_win].breakindent
  vim.wo[win].breakindentopt = vim.wo[parent_win].breakindentopt
  vim.wo[win].showbreak = vim.wo[parent_win].showbreak
end

---@param parent_win number
---@param win number
---@param show_line_numbers boolean
local function sync_edit_window_chrome(parent_win, win, show_line_numbers)
  if show_line_numbers then
    vim.wo[win].number = vim.wo[parent_win].number
    vim.wo[win].relativenumber = vim.wo[parent_win].relativenumber
    vim.wo[win].numberwidth = vim.wo[parent_win].numberwidth
    vim.wo[win].signcolumn = vim.wo[parent_win].signcolumn
  else
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = 'no'
  end

  sync_edit_window_display_options(parent_win, win)
end

-- Intersect the cell with the notebook's text area. Both heights are in
-- screen rows, including wrapped text and virtual output above the cell.
local function edit_geometry(parent, start_line, end_line, show_numbers)
  local view = vim.api.nvim_win_call(parent, vim.fn.winsaveview)
  local info = vim.fn.getwininfo(parent)[1]
  local top = view.topline - 1
  local first = math.max(start_line, top)
  if first > end_line then return end

  local row = view.topfill
  if first > top then
    row = row + vim.api.nvim_win_text_height(parent, {
      start_row = top, start_vcol = view.skipcol, end_row = first, end_vcol = 0,
    }).all
  end
  if row >= info.height then return end

  local skipcol = first == top and view.skipcol or 0
  local height = info.height - row
  if end_line + 1 <= info.botline then
    height = math.min(height, vim.api.nvim_win_text_height(parent, {
      start_row = first, start_vcol = skipcol, end_row = end_line,
    }).all)
  end
  local col = show_numbers and 0 or info.textoff
  return {
    relative = 'win', win = parent, row = row + info.winbar, col = col,
    width = math.max(info.width - col, 1), height = math.max(height, 1),
    anchor = 'NW', border = 'none', zindex = EDIT_ZINDEX,
  }, { topline = first - start_line + 1, skipcol = skipcol, leftcol = view.leftcol }
end

---@param edit_buf number
---@return string
local function edit_window_group_name(edit_buf)
  return 'NotebookEditWindow_' .. edit_buf
end

---Realign the edit overlay to its parent window or close it if detached.
---@param state NotebookState
---@param reason? 'parent_cursor'|'output'
local function refresh_edit_window(state, reason)
  local edit = state.edit_state
  if not edit then
    return
  end

  if not vim.api.nvim_win_is_valid(edit.win) then
    M.close(state)
    return
  end

  if not state.facade_buf or not vim.api.nvim_buf_is_valid(state.facade_buf) then
    M.close(state)
    return
  end

  if not vim.api.nvim_win_is_valid(edit.parent_win) or vim.api.nvim_win_get_buf(edit.parent_win) ~= state.facade_buf then
    M.close(state)
    return
  end

  local config = require('ipynb.config').get()
  local geometry, view = edit_geometry(edit.parent_win, edit.start_line, edit.end_line, config.float.show_line_numbers)
  if not geometry and reason == 'output' then
    -- A tall output can push the entire cell offscreen between redraws.
    local edit_view = vim.api.nvim_win_call(edit.win, vim.fn.winsaveview)
    vim.api.nvim_win_call(edit.parent_win, function()
      vim.fn.winrestview({
        topline = edit.start_line + edit_view.topline, topfill = 0, skipcol = edit_view.skipcol,
        lnum = edit.start_line + edit_view.lnum, col = edit_view.col,
      })
    end)
    geometry, view = edit_geometry(edit.parent_win, edit.start_line, edit.end_line, config.float.show_line_numbers)
  end
  if not geometry then
    M.close(state)
    return
  end
  sync_edit_window_chrome(edit.parent_win, edit.win, config.float.show_line_numbers)
  vim.api.nvim_win_set_config(edit.win, geometry)
  if reason == 'parent_cursor' then
    local cursor = vim.api.nvim_win_get_cursor(edit.parent_win)
    local line = math.max(1, math.min(cursor[1] - edit.start_line, vim.api.nvim_buf_line_count(edit.buf)))
    vim.api.nvim_win_set_cursor(edit.win, { line, cursor[2] })
  end
  vim.api.nvim_win_call(edit.win, function() vim.fn.winrestview(view) end)
end

-- Output virtual lines can move the edited cell without triggering WinScrolled.
function M.refresh_after_output(state, cell_idx)
  local edit = state.edit_state
  if edit and cell_idx < edit.cell_idx then
    refresh_edit_window(state, 'output')
  end
end

---Get or create edit buffer for a cell
---@param cell Cell
---@param lines string[]
---@return number buf
local function replace_buf_lines(buf, lines)
  local was_modifiable = vim.bo[buf].modifiable
  if not was_modifiable then
    vim.bo[buf].modifiable = true
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  if not was_modifiable then
    vim.bo[buf].modifiable = false
  end
end

-- Reposition the open editor when a notebook-wide edit changes earlier cells.
function M.refresh_after_cell_edits(state, updates)
  local edit = state.edit_state
  if not edit then return end
  local lines = updates[edit.cell_idx]
  if lines then
    replace_buf_lines(edit.buf, lines)
    edit.last_changedtick = vim.api.nvim_buf_get_changedtick(edit.buf)
  end
  edit.start_line, edit.end_line = require('ipynb.cells').get_content_range(state, edit.cell_idx)
  refresh_edit_window(state)
end

---@param path string|nil
---@return string|nil
local function normalize_source_path(path)
  if not path or path == '' then
    return nil
  end
  return vim.fn.fnamemodify(path, ':p')
end

---@param buf number
---@param source_path string|nil
---@param cell_id string|nil
local function set_edit_buffer_identity(buf, source_path, cell_id)
  vim.b[buf].ipynb_is_edit_buffer = true
  vim.b[buf].ipynb_edit_source_path = normalize_source_path(source_path)
  vim.b[buf].ipynb_edit_cell_id = cell_id
end

---@param source_path string|nil
---@param cell_id string|nil
---@return number|nil
local function find_reusable_edit_buf(source_path, cell_id)
  local normalized = normalize_source_path(source_path)
  if not normalized or not cell_id then
    return nil
  end

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf)
      and vim.b[buf].ipynb_is_edit_buffer
      and vim.b[buf].ipynb_edit_source_path == normalized
      and vim.b[buf].ipynb_edit_cell_id == cell_id then
      return buf
    end
  end

  return nil
end

local function get_or_create_edit_buf(cell, lines)
  -- Reuse existing buffer if valid (preserves undo history)
  if cell.edit_buf and vim.api.nvim_buf_is_valid(cell.edit_buf) then
    -- Refresh content from facade (may have changed via undo/redo)
    local current = vim.api.nvim_buf_get_lines(cell.edit_buf, 0, -1, false)
    if table.concat(current, '\n') ~= table.concat(lines, '\n') then
      replace_buf_lines(cell.edit_buf, lines)
    end
    return cell.edit_buf
  end

  -- Resolve language and intended buffer name before creating a new buffer.
  local state = require('ipynb.state').get()
  local lang = 'python' -- default
  if cell.type == 'code' then
    if state and state.facade_buf then
      lang = vim.b[state.facade_buf].ipynb_language or 'python'
    end
  else
    lang = 'markdown'
  end
  local notebook_name = state and state.source_path and vim.fn.fnamemodify(state.source_path, ':t') or 'notebook'
  local buffer_name = string.format('[%s:%s]', notebook_name, cell.id or 'cell')

  -- Reuse the hidden edit buffer from the same notebook/cell after reload/reopen.
  local existing = find_reusable_edit_buf(state and state.source_path, cell.id)
  if existing and vim.api.nvim_buf_is_valid(existing) then
    M.register_edit_buffer(existing)
    vim.bo[existing].bufhidden = 'hide'
    vim.bo[existing].buftype = 'acwrite'
    vim.bo[existing].swapfile = false
    vim.bo[existing].filetype = lang
    pcall(vim.treesitter.start, existing, lang)
    vim.b[existing].ipynb_edit_lang = lang
    local current = vim.api.nvim_buf_get_lines(existing, 0, -1, false)
    if table.concat(current, '\n') ~= table.concat(lines, '\n') then
      replace_buf_lines(existing, lines)
    end
    set_edit_buffer_identity(existing, state and state.source_path, cell.id)
    cell.edit_buf = existing
    return existing
  end

  -- Create new buffer (unlisted, not scratch - we'll set buftype manually)
  local buf = vim.api.nvim_create_buf(false, false)

  -- Register as edit buffer to suppress change tracking errors
  M.register_edit_buffer(buf)

  -- Give buffer a name (required for :w to work with acwrite)
  local ok_named = pcall(vim.api.nvim_buf_set_name, buf, buffer_name)
  if not ok_named then
    -- Last-resort suffix avoids hard failure if another buffer races this name.
    vim.api.nvim_buf_set_name(buf, string.format('%s#%d', buffer_name, buf))
  end

  vim.bo[buf].bufhidden = 'hide' -- Keep buffer when window closes
  -- Use 'acwrite' so :w triggers BufWriteCmd instead of E382 error
  vim.bo[buf].buftype = 'acwrite'
  vim.bo[buf].swapfile = false

  -- Set filetype to enable user's FileType autocmds (for LSP keymaps like gr, gd)
  -- Our buffer name pattern [notebook.ipynb:cell_id] doesn't match lspconfig's
  -- bufname_valid() check, so LSP won't try to attach directly
  -- Our get_clients/buf_request wrappers proxy LSP requests to the shadow buffer
  vim.bo[buf].filetype = lang

  -- Also start treesitter explicitly in case filetype autocmd doesn't
  pcall(vim.treesitter.start, buf, lang)

  -- Store the language for reference (used by our LSP wrappers)
  vim.b[buf].ipynb_edit_lang = lang
  set_edit_buffer_identity(buf, state and state.source_path, cell.id)

  -- Setup BufWriteCmd to save the notebook when :w is used in edit buffer
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    buffer = buf,
    callback = function(args)
      -- Use get_from_edit_buf since we're in the edit buffer, not facade
      local current_state = require('ipynb.state').get_from_edit_buf(args.buf)
      if current_state then
        require('ipynb.io').save_notebook(current_state.facade_buf)
        -- Clear modified flag on the edit buffer too
        vim.bo[args.buf].modified = false
      end
    end,
  })

  -- Enable undo in edit buffers for natural undo behavior while typing
  -- Facade undo syncs at natural break points (InsertLeave, etc.)
  replace_buf_lines(buf, lines)

  -- Store in cell for reuse
  cell.edit_buf = buf
  return buf
end

---Open edit float for current cell
---@param state NotebookState
---@param mode string|nil "append" to position cursor at end
function M.open(state, mode)
  local cells_mod = require('ipynb.cells')
  local config = require('ipynb.config').get()

  -- Get current window (facade window)
  local parent_win = vim.api.nvim_get_current_win()

  -- Get current cursor position in facade (1-indexed)
  local facade_cursor = vim.api.nvim_win_get_cursor(0)
  local cursor_line = facade_cursor[1] - 1  -- 0-indexed
  local cursor_col = facade_cursor[2]

  local cell_idx, cell = cells_mod.get_cell_at_line(state, cursor_line)

  if not cell_idx or not cell then
    vim.notify('No cell at cursor', vim.log.levels.WARN)
    return
  end

  -- Close existing edit float if open (but keep buffer)
  if state.edit_state then
    M.close(state)
  end

  -- Get cell content range
  local content_start, content_end = cells_mod.get_content_range(state, cell_idx)
  if not content_start or not content_end then
    vim.notify('Could not get cell content range', vim.log.levels.WARN)
    return
  end

  -- Get lines from facade buffer (content only, no markers)
  local lines = vim.api.nvim_buf_get_lines(state.facade_buf, content_start, content_end + 1, false)

  -- Get or create edit buffer for this cell
  local buf = get_or_create_edit_buf(cell, lines)

  local geometry = edit_geometry(parent_win, content_start, content_end, config.float.show_line_numbers)
  if not geometry then
    -- Opening from a border at the very edge may leave no content visible.
    local nearest = math.max(content_start, math.min(cursor_line, content_end))
    vim.api.nvim_win_set_cursor(parent_win, { nearest + 1, 0 })
    geometry = edit_geometry(parent_win, content_start, content_end, config.float.show_line_numbers)
  end
  if not geometry then return end
  local win = vim.api.nvim_open_win(buf, true, geometry)
  vim.wo[win].scrolloff = 0
  vim.wo[win].smoothscroll = vim.wo[parent_win].smoothscroll

  -- Copy window settings from parent to match appearance
  sync_edit_window_chrome(parent_win, win, config.float.show_line_numbers)

  -- Store edit state (track by cell_id for stability across undo)
  state.edit_state = {
    buf = buf,
    win = win,
    parent_win = parent_win,
    cell_idx = cell_idx,
    cell_id = cell.id,  -- Track by ID for stability across undo
    start_line = content_start,
    end_line = content_end,
    last_changedtick = vim.api.nvim_buf_get_changedtick(buf),  -- Track for spurious TextChangedI detection
  }
  refresh_edit_window(state, 'parent_cursor')

  -- Re-render visuals to show active border (must be after edit_state is set)
  local visuals = require('ipynb.visuals')
  visuals.render_all(state)

  -- Keep facade modifiable during edit session (avoids undo chain breaks from toggling)
  vim.bo[state.facade_buf].modifiable = true

  -- Setup real-time sync (once per buffer to preserve undo tracking state)
  if vim.b[buf].notebook_sync_attached ~= state.facade_buf then
    M.setup_sync(state, buf)
    vim.b[buf].notebook_sync_attached = state.facade_buf
  end

  -- Setup cursor sync (uses augroup with clear=true, safe to call repeatedly)
  M.setup_cursor_sync(state)
  M.setup_window_sync(state)

  -- Setup keymaps (once per buffer)
  if vim.b[buf].notebook_keymaps_set ~= state.facade_buf then
    M.setup_edit_keymaps(state)
    vim.b[buf].notebook_keymaps_set = state.facade_buf
  end

  -- Fire LspAttach for code cells so user's LSP keymaps (gr, gd, K, etc.) get set up
  -- This is needed because user's keymaps are typically set in LspAttach callbacks,
  -- not FileType callbacks. Setting filetype alone isn't enough.
  if cell.type == 'code' and not vim.b[buf].notebook_lsp_attach_fired then
    vim.b[buf].notebook_lsp_attach_fired = true
    M.fire_lsp_attach(state, buf)
  end

  if cell.type == 'code' then
    require('ipynb.lsp.references').setup_keys(state)
  end

  -- Setup LSP completion and diagnostics for code cells
  local lsp_mod = require('ipynb.lsp')
  lsp_mod.setup_completion(state)
  lsp_mod.setup_edit_diagnostics(state)

  -- Calculate relative position within cell content
  local relative_line = cursor_line - content_start + 1  -- 1-indexed for nvim_win_set_cursor
  local max_line = vim.api.nvim_buf_line_count(buf)

  -- Track if cursor was on border (for adjusting 'o'/'O' behavior)
  local was_before_content = relative_line < 1
  local was_after_content = relative_line > max_line

  -- Clamp to valid range
  if relative_line < 1 then
    relative_line = 1
  elseif relative_line > max_line then
    relative_line = max_line
  end

  -- Get the line length to clamp column
  local line_content = vim.api.nvim_buf_get_lines(buf, relative_line - 1, relative_line, false)[1] or ''
  local max_col = #line_content
  local target_col = math.min(cursor_col, max_col)

  -- Position cursor and enter appropriate mode
  vim.api.nvim_win_set_cursor(state.edit_state.win, { relative_line, target_col })

  if mode == 'i' then
    -- insert at cursor
    vim.cmd('startinsert')
  elseif mode == 'a' then
    -- append after cursor
    vim.cmd('normal! l')
    vim.cmd('startinsert')
  elseif mode == 'A' then
    -- append at end of line
    vim.cmd('startinsert!')
  elseif mode == 'I' then
    -- insert at beginning of line (first non-blank)
    vim.cmd('normal! ^')
    vim.cmd('startinsert')
  elseif mode == 'o' then
    -- open line below (but if cursor was on top border, open above to insert at top)
    if was_before_content then
      vim.cmd('normal! O')
    else
      vim.cmd('normal! o')
    end
    vim.cmd('startinsert')
  elseif mode == 'O' then
    -- open line above (but if cursor was on bottom border, open below to insert at bottom)
    if was_after_content then
      vim.cmd('normal! o')
    else
      vim.cmd('normal! O')
    end
    vim.cmd('startinsert')
  end
  -- mode == nil: stay in normal mode at cursor position
end

-- TextChanged events can still be pending when focus moves or the float
-- closes. Share the write path so the final change reaches all three copies.
local function sync_pending_edit(state, edit)
  local tick = vim.api.nvim_buf_get_changedtick(edit.buf)
  if tick == edit.last_changedtick then return false end

  local lines = vim.api.nvim_buf_get_lines(edit.buf, 0, -1, false)
  local old_end = edit.end_line + 1
  local previous = vim.api.nvim_buf_get_lines(state.facade_buf, edit.start_line, old_end, false)
  if vim.deep_equal(lines, previous) then
    edit.last_changedtick = tick
    return false
  end

  local cell = state.cells[edit.cell_idx]
  if edit.insert_synced then
    vim.api.nvim_buf_call(state.facade_buf, function() pcall(vim.cmd.undojoin) end)
  end
  set_facade_lines(state.facade_buf, edit.start_line, old_end, lines)
  require('ipynb.lsp').sync_shadow_region(state, edit.start_line, old_end, lines, cell.type)
  cell.source = table.concat(lines, '\n')
  edit.end_line = edit.start_line + #lines - 1
  edit.last_changedtick = tick
  return true
end

-- Completion can request the current text before the TextChangedI callback.
-- Both callers must update undo grouping, cell boundaries and the shadow together.
function M.sync_edit(state, inserting)
  local edit = state.edit_state
  if state.skip_sync or not edit then return end
  local old_end = edit.end_line
  local changed = sync_pending_edit(state, edit)
  if changed then
    require('ipynb.lsp').refresh_facade_diagnostics(state)
    refresh_edit_window(state)
    if edit.end_line ~= old_end then
      require('ipynb.cells').place_markers(state)
      if not inserting then
        require('ipynb.visuals').render_all(state)
        local images = require('ipynb.images')
        if images.is_available() then images.sync_positions(state) end
      end
    end
  end
  if inserting then
    edit.insert_synced = edit.insert_synced or changed
  elseif changed or edit.insert_synced then
    edit.insert_synced = false
    vim.api.nvim_buf_call(state.facade_buf, function()
      vim.cmd('let &undolevels = &undolevels')
    end)
  end
end

---Setup real-time sync from edit buffer to facade and shadow.
function M.setup_sync(state, buf)
  local group = vim.api.nvim_create_augroup('NotebookSync_' .. buf, { clear = true })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'InsertLeave' }, {
    group = group,
    buffer = buf,
    callback = function(ev)
      if state.edit_state and state.edit_state.buf == buf then
        M.sync_edit(state, ev.event == 'TextChangedI')
      end
    end,
  })
end

---Setup cursor sync from edit buffer to facade
---@param state NotebookState
function M.setup_cursor_sync(state)
  local edit = state.edit_state
  if not edit then return end

  -- Use buffer-specific augroup with clear=true to prevent accumulation
  local group_name = 'NotebookCursorSync_' .. edit.buf
  local group = vim.api.nvim_create_augroup(group_name, { clear = true })

  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
    group = group,
    buffer = edit.buf,
    callback = function()
      -- Defer to let facade sync complete first (terminal paste can cause rapid events)
      vim.schedule(function()
        if state.edit_state ~= edit then
          return
        end
        local current_edit = state.edit_state --[[@as EditState]]
        if not vim.api.nvim_win_is_valid(current_edit.parent_win) then
          return
        end
        if not vim.api.nvim_win_is_valid(current_edit.win) then
          return
        end

        -- Get cursor position in edit buffer (1-indexed)
        local edit_cursor = vim.api.nvim_win_get_cursor(current_edit.win)
        local edit_line = edit_cursor[1]
        local edit_col = edit_cursor[2]

        -- Translate to facade position
        local facade_line = current_edit.start_line + edit_line -- start_line is 0-indexed, edit_line is 1-indexed

        -- Update facade cursor without changing focus
        if facade_line <= vim.api.nvim_buf_line_count(state.facade_buf) then
          vim.api.nvim_win_set_cursor(current_edit.parent_win, { facade_line, edit_col })
          refresh_edit_window(state)
        end
      end)
    end,
  })
end

---Keep the edit float aligned with the parent notebook window.
---@param state NotebookState
function M.setup_window_sync(state)
  local edit = state.edit_state
  if not edit then return end

  local edit_buf = edit.buf
  local group = vim.api.nvim_create_augroup(edit_window_group_name(edit_buf), { clear = true })

  local opts = { buffer = edit_buf, silent = true }
  -- Scroll the notebook first. The edit buffer shows the resulting slice
  -- of the cell, even when the mouse is over the floating window.
  for _, direction in ipairs({ 'Up', 'Down' }) do
    local scroll = direction == 'Up' and '<C-y>' or '<C-e>'
    local wheel = '<ScrollWheel' .. direction .. '>'
    local function scroll_parent(count)
      if state.edit_state ~= edit or count == 0 then return end
      local key = vim.api.nvim_replace_termcodes(scroll, true, false, true)
      vim.api.nvim_win_call(edit.parent_win, function()
        vim.cmd.normal({ args = { count .. key }, bang = true })
      end)
      refresh_edit_window(state, 'parent_cursor')
    end
    vim.keymap.set({ 'n', 'x' }, scroll, function() scroll_parent(vim.v.count1) end, opts)
    vim.keymap.set({ 'n', 'i', 'x' }, wheel, function()
      local target = vim.fn.getmousepos().winid
      if target ~= edit.win and target ~= edit.parent_win then
        return wheel
      end
      local rows = tonumber(vim.o.mousescroll:match('ver:(%d+)')) or 3
      local count = rows * vim.v.count1
      vim.schedule(function()
        if state.edit_state == edit then scroll_parent(count) end
      end)
      return ''
    end, vim.tbl_extend('force', opts, { expr = true }))
  end

  local function refresh_or_close()
    vim.schedule(function()
      if not state.edit_state or state.edit_state.buf ~= edit_buf then
        return
      end
      refresh_edit_window(state)
    end)
  end

  vim.api.nvim_create_autocmd({ 'WinEnter', 'BufEnter' }, {
    group = group,
    callback = function(args)
      local win = vim.api.nvim_get_current_win()
      local origin = state.reference_origin
      if origin and origin.edit == edit and (win == edit.win or win == edit.parent_win) then
        vim.schedule(function() require('ipynb.lsp.references').finish_jump(state, origin, win) end)
        return
      end
      if args.buf ~= state.facade_buf or vim.wo[win].previewwindow then return end
      if vim.api.nvim_win_get_config(win).relative ~= '' and win ~= edit.win then return end
      if state.edit_state == edit then M.close(state) end
    end,
  })

  vim.api.nvim_create_autocmd({ 'WinResized', 'WinEnter' }, {
    group = group,
    callback = refresh_or_close,
  })

  vim.api.nvim_create_autocmd('WinScrolled', {
    group = group,
    callback = function()
      if not vim.v.event[tostring(edit.parent_win)] then return end
      vim.schedule(function()
        if state.edit_state == edit then refresh_edit_window(state, 'parent_cursor') end
      end)
    end,
  })

  -- Diagnostics can make an automatic sign column appear without resizing the
  -- window. Refresh after they change so the overlay still matches the usable
  -- text width.
  vim.api.nvim_create_autocmd('DiagnosticChanged', {
    group = group,
    buffer = state.facade_buf,
    callback = refresh_or_close,
  })

  vim.api.nvim_create_autocmd('BufWinLeave', {
    group = group,
    buffer = state.facade_buf,
    callback = refresh_or_close,
  })

end

---Setup keymaps for edit float
---@param state NotebookState
function M.setup_edit_keymaps(state)
  if not state.edit_state then return end
  local buf = state.edit_state.buf
  local opts = { buffer = buf, silent = true }
  local config = require('ipynb.config').get()
  local km = config.keymaps

  -- Exit edit mode (Esc only, q reserved for macros)
  vim.keymap.set('n', '<Esc>', function()
    M.close(state)
  end, vim.tbl_extend('force', opts, { desc = 'Close edit float' }))

  -- Navigate to adjacent cells
  vim.keymap.set('n', '<C-j>', function()
    M.edit_next_cell(state)
  end, vim.tbl_extend('force', opts, { desc = 'Edit next cell' }))

  vim.keymap.set('n', '<C-k>', function()
    M.edit_prev_cell(state)
  end, vim.tbl_extend('force', opts, { desc = 'Edit previous cell' }))

  -- Global undo/redo (operates on facade buffer)
  vim.keymap.set('n', 'u', function()
    M.global_undo(state)
  end, vim.tbl_extend('force', opts, { desc = 'Global undo' }))

  vim.keymap.set('n', '<C-r>', function()
    M.global_redo(state)
  end, vim.tbl_extend('force', opts, { desc = 'Global redo' }))

  -- Execute cell and stay in edit mode
  vim.keymap.set({ 'n', 'i' }, '<C-CR>', function()
    local edit = state.edit_state
    if not edit then return end
    local cell = state.cells[edit.cell_idx]
    if cell and cell.type == 'code' then
      require('ipynb.kernel').execute(state, edit.cell_idx)
    end
  end, vim.tbl_extend('force', opts, { desc = 'Execute cell (stay in edit)' }))

  -- Execute cell and move to next (close float)
  local function execute_and_next()
    local edit = state.edit_state
    if not edit then return end
    local cell_idx = edit.cell_idx
    local cell = state.cells[cell_idx]

    -- Exit insert mode if needed
    if vim.fn.mode() == 'i' then
      vim.cmd('stopinsert')
    end

    -- Execute if code cell
    if cell and cell.type == 'code' then
      require('ipynb.kernel').execute(state, cell_idx)
    end

    -- Close float and move to next cell
    M.close(state)
    if cell_idx < #state.cells then
      require('ipynb.cells').goto_next_cell(state)
    end
  end

  vim.keymap.set({ 'n', 'i' }, '<S-CR>', execute_and_next,
    vim.tbl_extend('force', opts, { desc = 'Execute cell, move next' }))

  -- Fallback for terminals without <S-CR> support
  vim.keymap.set('n', km.menu_execute_and_next, execute_and_next,
    vim.tbl_extend('force', opts, { desc = 'Execute cell, move next' }))

  -- Execute cell (stay in edit) - menu key version
  vim.keymap.set('n', km.menu_execute_cell, function()
    local edit = state.edit_state
    if not edit then return end
    local cell = state.cells[edit.cell_idx]
    if cell and cell.type == 'code' then
      require('ipynb.kernel').execute(state, edit.cell_idx)
    end
  end, vim.tbl_extend('force', opts, { desc = 'Execute cell' }))

  -- Cell operations (close edit, perform action)
  vim.keymap.set('n', km.add_cell_above, function()
    M.close(state)
    require('ipynb.keymaps').add_cell_above(state)
  end, vim.tbl_extend('force', opts, { desc = 'Cell add above' }))

  vim.keymap.set('n', km.add_cell_below, function()
    M.close(state)
    require('ipynb.keymaps').add_cell_below(state)
  end, vim.tbl_extend('force', opts, { desc = 'Cell add below' }))

  vim.keymap.set('n', km.make_markdown, function()
    local edit = state.edit_state
    if edit then
      require('ipynb.facade').set_cell_type(state, edit.cell_idx, 'markdown')
    end
  end, vim.tbl_extend('force', opts, { desc = 'Cell type: markdown' }))

  vim.keymap.set('n', km.make_code, function()
    local edit = state.edit_state
    if edit then
      require('ipynb.facade').set_cell_type(state, edit.cell_idx, 'code')
    end
  end, vim.tbl_extend('force', opts, { desc = 'Cell type: code' }))

  vim.keymap.set('n', km.make_raw, function()
    local edit = state.edit_state
    if edit then
      require('ipynb.facade').set_cell_type(state, edit.cell_idx, 'raw')
    end
  end, vim.tbl_extend('force', opts, { desc = 'Cell type: raw' }))

  -- Output operations
  vim.keymap.set('n', km.open_output, function()
    require('ipynb.output').open_output_float(state)
  end, vim.tbl_extend('force', opts, { desc = 'Output open' }))

  vim.keymap.set('n', km.clear_output, function()
    local edit = state.edit_state
    if edit then
      require('ipynb.output').clear_outputs(state, edit.cell_idx)
    end
  end, vim.tbl_extend('force', opts, { desc = 'Output clear' }))

  vim.keymap.set('n', km.clear_all_outputs, function()
    require('ipynb.keymaps').clear_all_outputs(state)
  end, vim.tbl_extend('force', opts, { desc = 'Output clear all' }))

  -- Kernel operations
  vim.keymap.set('n', km.kernel_interrupt, function()
    require('ipynb.kernel').interrupt(state)
  end, vim.tbl_extend('force', opts, { desc = 'Kernel interrupt' }))

  vim.keymap.set('n', km.kernel_restart, function()
    require('ipynb.kernel').restart(state, true)
  end, vim.tbl_extend('force', opts, { desc = 'Kernel restart' }))

  vim.keymap.set('n', km.kernel_start, function()
    require('ipynb.kernel').connect(state, {})
  end, vim.tbl_extend('force', opts, { desc = 'Kernel start' }))

  vim.keymap.set('n', km.kernel_shutdown, function()
    require('ipynb.kernel').shutdown(state)
  end, vim.tbl_extend('force', opts, { desc = 'Kernel shutdown' }))

  vim.keymap.set('n', km.kernel_info, function()
    require('ipynb.keymaps').kernel_info(state)
  end, vim.tbl_extend('force', opts, { desc = 'Kernel info' }))

  -- Jump to cell (closes edit, opens picker)
  vim.keymap.set('n', km.jump_to_cell, function()
    M.close(state)
    require('ipynb.picker').jump_to_cell()
  end, vim.tbl_extend('force', opts, { desc = 'Jump to cell' }))

  -- Inspector (also available in edit mode)
  vim.keymap.set('n', km.variable_inspect, function()
    require('ipynb.inspector').show_variable_at_cursor(state)
  end, vim.tbl_extend('force', opts, { desc = 'Inspect variable' }))

  vim.keymap.set('n', km.cell_variables, function()
    require('ipynb.inspector').show_cell_variables(state)
  end, vim.tbl_extend('force', opts, { desc = 'Inspect cell' }))

  vim.keymap.set('n', km.toggle_auto_hover, function()
    require('ipynb.inspector').toggle_auto_hover()
  end, vim.tbl_extend('force', opts, { desc = 'Inspect auto-hover toggle' }))

  -- Setup auto-hover on CursorHold for edit buffer
  require('ipynb.inspector').setup_auto_hover(state, buf)


end

---Perform global undo or redo on facade buffer and refresh edit buffer
---@param state NotebookState
---@param cmd "undo"|"redo" The command to execute
local function global_undo_redo(state, cmd)
  if not vim.api.nvim_buf_is_valid(state.facade_buf) then
    return
  end

  -- Check undo state before to see if anything changes
  local seq_before = vim.api.nvim_buf_call(state.facade_buf, function()
    return vim.fn.undotree().seq_cur
  end)

  -- Perform undo/redo on facade buffer
  -- Facade is kept modifiable during edit session (open/close handle that)
  local was_modifiable = vim.bo[state.facade_buf].modifiable
  if not was_modifiable then
    vim.bo[state.facade_buf].modifiable = true
  end

  vim.api.nvim_buf_call(state.facade_buf, function()
    vim.cmd('silent! ' .. cmd)
  end)

  if not was_modifiable then
    vim.bo[state.facade_buf].modifiable = false
  end

  -- Check if undo/redo actually changed anything
  local seq_after = vim.api.nvim_buf_call(state.facade_buf, function()
    return vim.fn.undotree().seq_cur
  end)
  if seq_before == seq_after then
    return
  end

  -- Sync cells from updated facade and re-place markers
  local cells_mod = require('ipynb.cells')
  cells_mod.sync_cells_from_facade(state)
  cells_mod.place_markers(state)

  -- Correct cursor position if it landed on a cell border after undo/redo
  -- Find the facade window and ensure cursor is inside cell content, not on marker
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == state.facade_buf then
      local cursor = vim.api.nvim_win_get_cursor(win)
      local line = cursor[1] - 1  -- 0-indexed
      local cell_idx = cells_mod.get_cell_at_line(state, line)
      if cell_idx then
        local content_start, content_end = cells_mod.get_content_range(state, cell_idx)
        if content_start and content_end then
          -- If cursor is outside content range (on marker), move it inside
          if line < content_start then
            pcall(vim.api.nvim_win_set_cursor, win, { content_start + 1, cursor[2] })
          elseif line > content_end then
            pcall(vim.api.nvim_win_set_cursor, win, { content_end + 1, cursor[2] })
          end
        end
      end
      break
    end
  end

  -- Refresh the active edit buffer directly from facade
  -- Set skip_sync and delay resetting it until after deferred autocmds run
  state.skip_sync = true
  if state.edit_state and vim.api.nvim_buf_is_valid(state.edit_state.buf) then
    local target_cell_id = state.edit_state.cell_id
    for i, cell in ipairs(state.cells) do
      if cell.id == target_cell_id then
        local content_start, content_end = cells_mod.get_content_range(state, i)
        if content_start and content_end then
          local lines = vim.api.nvim_buf_get_lines(state.facade_buf, content_start, content_end + 1, false)
          vim.api.nvim_buf_set_lines(state.edit_state.buf, 0, -1, false, lines)

          cell.edit_buf = state.edit_state.buf
          state.edit_state.cell_idx = i
          state.edit_state.start_line = content_start
          state.edit_state.end_line = content_end

          refresh_edit_window(state)
        end
        break
      end
    end
  end
  -- Delay resetting skip_sync until after any deferred TextChanged autocmds
  vim.schedule(function()
    state.skip_sync = false
  end)

  -- Update shadow buffer
  local lsp_mod = require('ipynb.lsp')
  lsp_mod.refresh_shadow(state)

  -- Defer visual and output updates to avoid signcols race condition
  vim.schedule(function()
    local visuals = require('ipynb.visuals')
    visuals.render_all(state)

    local output_mod = require('ipynb.output')
    output_mod.render_all(state)

    local images_mod = require('ipynb.images')
    if images_mod.is_available() then
      images_mod.sync_positions(state)
    end
  end)
end

---Perform global undo on facade buffer and refresh edit buffer
---@param state NotebookState
function M.global_undo(state)
  global_undo_redo(state, 'undo')
end

---Perform global redo on facade buffer and refresh edit buffer
---@param state NotebookState
function M.global_redo(state)
  global_undo_redo(state, 'redo')
end

---Close the edit float without writing it back to its cell, for when the
---document under it is replaced (reloaded from disk).
---@param state NotebookState
function M.discard(state)
  local edit = state.edit_state
  if not edit then
    return
  end
  state.edit_state = nil
  pcall(vim.api.nvim_del_augroup_by_name, edit_window_group_name(edit.buf))
  if vim.api.nvim_buf_is_valid(edit.buf) then
    vim.bo[edit.buf].modified = false
  end
  if vim.api.nvim_win_is_valid(edit.win) then
    vim.api.nvim_win_close(edit.win, true)
  end
end

---Close edit float
---@param state NotebookState
function M.close(state)
  if not state.edit_state then
    return
  end

  local edit = state.edit_state --[[@as EditState]]
  local facade_valid = state.facade_buf and vim.api.nvim_buf_is_valid(state.facade_buf)
  local return_to_parent = vim.api.nvim_get_current_win() == edit.win

  if facade_valid and vim.api.nvim_buf_is_valid(edit.buf) then
    sync_pending_edit(state, edit)
    vim.bo[edit.buf].modified = false
  end

  -- Closing the float can itself fire WinEnter on the notebook.
  state.edit_state = nil
  pcall(vim.api.nvim_del_augroup_by_name, edit_window_group_name(edit.buf))
  if facade_valid then vim.bo[state.facade_buf].modifiable = false end
  if vim.api.nvim_win_is_valid(edit.win) then
    vim.api.nvim_win_close(edit.win, true)
  end
  if not facade_valid then return end

  -- Refresh facade markers and visuals
  local cells_mod = require('ipynb.cells')
  cells_mod.refresh_markers(state)

  local visuals = require('ipynb.visuals')
  visuals.render_all(state)

  -- Refresh diagnostics on facade
  require('ipynb.lsp').refresh_facade_diagnostics(state)

  if return_to_parent and vim.api.nvim_win_is_valid(edit.parent_win)
      and vim.api.nvim_win_get_buf(edit.parent_win) == state.facade_buf then
    vim.api.nvim_set_current_win(edit.parent_win)
  end
end

---Edit adjacent cell (next or previous)
---@param state NotebookState
---@param direction number 1 for next, -1 for previous
local function edit_adjacent_cell(state, direction)
  if not state.edit_state then
    return
  end

  local target_idx = state.edit_state.cell_idx + direction
  local valid = (direction > 0 and target_idx <= #state.cells) or (direction < 0 and target_idx >= 1)

  if valid then
    M.close(state)
    local cells_mod = require('ipynb.cells')
    local start_line = cells_mod.get_cell_range(state, target_idx)
    vim.api.nvim_win_set_cursor(0, { start_line + 2, 0 })
    vim.schedule(function()
      M.open(state)
    end)
  end
end

---Edit next cell
---@param state NotebookState
function M.edit_next_cell(state)
  edit_adjacent_cell(state, 1)
end

---Edit previous cell
---@param state NotebookState
function M.edit_prev_cell(state)
  edit_adjacent_cell(state, -1)
end

return M
