-- ipynb/lsp/completion.lua - Completion and edit buffer diagnostics
-- Setup completion for edit float (proxy to shadow buffer)
-- Setup diagnostics filtering for edit float

local M = {}

-- Only protocol edit ranges carry document coordinates. Server-owned data,
-- snippet text and character offsets must survive completion/resolve verbatim.
local function shift_range(range, offset)
  range.start.line = range.start.line + offset
  range['end'].line = range['end'].line + offset
end

local function shift_edit_range(range, offset)
  if not range then return end
  if range.start then
    shift_range(range, offset)
  else
    shift_range(range.insert, offset)
    shift_range(range.replace, offset)
  end
end

local function shift_item(item, offset)
  local edit = item.textEdit
  if edit then shift_edit_range(edit.range or edit, offset) end
  for _, edit in ipairs(item.additionalTextEdits or {}) do
    shift_range(edit.range, offset)
  end
end

local function fits_cell(item, first, last)
  for _, edit in ipairs(item.additionalTextEdits or {}) do
    if edit.range.start.line < first or edit.range['end'].line > last then return false end
  end
  return true
end

function M.request_from_cell(client, request, state, method, params, handler)
  local edit = state.edit_state
  local original_params = params
  local version = vim.lsp.util.buf_versions[edit.buf]
  local resolving = method == 'completionItem/resolve'
  if resolving then
    params = vim.deepcopy(params)
    shift_item(params, edit.start_line)
  else
    require('ipynb.edit').sync_edit(state, vim.fn.mode():match('^[iR]') ~= nil)
    params = require('ipynb.lsp.util').rewrite_params(params, state, true, edit.start_line)
  end

  local first, last = edit.start_line, edit.end_line
  local callback = handler or client.handlers[method] or vim.lsp.handlers[method]
  return request(client, method, params, function(err, result, ctx, config)
    if result and not err then
      if resolving then
        if fits_cell(result, first, last) then
          shift_item(result, -first)
        else
          -- A completion client can only apply edits to its current buffer.
          err = { code = vim.lsp.protocol.ErrorCodes.RequestFailed, message = 'Completion edits span notebook cells' }
          result = nil
        end
      else
        local items = {}
        for _, item in ipairs(result.items or result) do
          if fits_cell(item, first, last) then
            shift_item(item, -first)
            items[#items + 1] = item
          end
        end
        if result.items then
          result.items = items
          shift_edit_range(result.itemDefaults and result.itemDefaults.editRange, -first)
        else
          result = items
        end
      end
    end
    local cell_ctx = vim.tbl_extend('force', ctx, { bufnr = edit.buf, params = original_params, version = version })
    return callback(err, result, cell_ctx, config)
  end, state.shadow_buf)
end

---Make an LSP request to the shadow buffer and return results
---Positions are 1:1 so no translation needed
---@param state NotebookState
---@param method string LSP method name
---@param params table LSP request params
---@param callback function Callback for results
function M.request(state, method, params, callback)
  if not state.shadow_buf or not vim.api.nvim_buf_is_valid(state.shadow_buf) then
    callback('Shadow buffer not available', nil)
    return
  end

  -- Update textDocument URI to point to shadow file
  if params.textDocument then
    params.textDocument.uri = vim.uri_from_fname(state.shadow_path)
  end

  vim.lsp.buf_request(state.shadow_buf, method, params, function(err, result, ctx, config)
    callback(err, result, ctx, config)
  end)
end

---Setup completion for edit float (proxy to shadow buffer)
---@param state NotebookState
function M.setup_completion(state)
  if not state.edit_state then
    return
  end

  local edit = state.edit_state
  local cell = state.cells[edit.cell_idx]

  -- Only setup completion for code cells
  if cell.type ~= 'code' then
    return
  end

  -- Manual completion trigger
  vim.keymap.set('i', '<C-Space>', function()
    local cursor = vim.api.nvim_win_get_cursor(0)
    local edit_line, edit_col = cursor[1] - 1, cursor[2]

    -- Translate to facade/shadow coordinates (1:1)
    local shadow_line = edit.start_line + edit_line

    local params = {
      textDocument = { uri = vim.uri_from_fname(state.shadow_path) },
      position = { line = shadow_line, character = edit_col },
    }

    M.request(state, 'textDocument/completion', params, function(err, result)
      if err or not result then
        return
      end

      -- Convert completion items
      local items = result.items or result
      local completions = {}
      for _, item in ipairs(items) do
        table.insert(completions, {
          word = item.insertText or item.label,
          abbr = item.label,
          kind = vim.lsp.protocol.CompletionItemKind[item.kind] or '',
          menu = item.detail or '',
        })
      end

      if #completions > 0 then
        vim.fn.complete(edit_col + 1, completions)
      end
    end)
  end, { buffer = edit.buf, desc = 'Trigger completion (via shadow)' })
end

---Setup diagnostics for edit float (filter to current cell)
---@param state NotebookState
function M.setup_edit_diagnostics(state)
  if not state.edit_state then
    return
  end

  local edit = state.edit_state
  local cell = state.cells[edit.cell_idx]
  local edit_diag_ns = vim.api.nvim_create_namespace('notebook_edit_diagnostics')

  -- Only setup for code cells
  if cell.type ~= 'code' then
    return
  end

  -- Watch for diagnostic changes on shadow buffer
  vim.api.nvim_create_autocmd('DiagnosticChanged', {
    buffer = state.shadow_buf,
    callback = function()
      if not state.edit_state or state.edit_state.buf ~= edit.buf then
        return true -- detach
      end
      if not vim.api.nvim_buf_is_valid(edit.buf) then
        return true -- detach
      end

      -- Get diagnostics from shadow buffer
      local shadow_diags = vim.diagnostic.get(state.shadow_buf)
      local edit_diags = {}

      for _, diag in ipairs(shadow_diags) do
        -- Check if diagnostic is within current cell's content range
        if diag.lnum >= edit.start_line and diag.lnum <= edit.end_line then
          -- Translate to edit buffer coordinates
          local translated = vim.deepcopy(diag)
          translated.lnum = diag.lnum - edit.start_line
          if diag.end_lnum then
            translated.end_lnum = diag.end_lnum - edit.start_line
          end
          table.insert(edit_diags, translated)
        end
      end

      -- Display on edit buffer
      vim.diagnostic.set(edit_diag_ns, edit.buf, edit_diags)
    end,
  })

  -- Trigger initial diagnostic refresh
  vim.schedule(function()
    vim.api.nvim_exec_autocmds('DiagnosticChanged', { buffer = state.shadow_buf })
  end)
end

---Detach LSP proxy (called when edit float closes)
---@param state NotebookState
function M.detach(state)
  -- Nothing to explicitly detach - autocmds will self-detach
  -- when they detect invalid buffers
end

return M
