-- A picker records its source window before it asks the language server.
-- Invoke the user's notebook mapping there so filename, row and picker options
-- are the same as when the user presses the key in the notebook.
local M = {}

function M.from_notebook(state, action)
  local edit = state.edit_state
  local pos = vim.api.nvim_win_get_cursor(edit.win)
  require('ipynb.edit').sync_edit(state, vim.fn.mode():match('^[iR]') ~= nil)
  vim.api.nvim_win_set_cursor(edit.parent_win, { edit.start_line + pos[1], pos[2] })
  local destination
  vim.api.nvim_win_call(edit.parent_win, function()
    action()
    destination = vim.api.nvim_get_current_win()
  end)
  -- Pickers can open synchronously inside win_call or later in an LSP callback.
  if destination ~= edit.parent_win and vim.api.nvim_win_is_valid(destination) then
    vim.api.nvim_set_current_win(destination)
  end
end

-- Filename-based pickers enter their destination before setting its cursor.
-- Reconcile the jump after both operations, using the final notebook row.
function M.finish_jump(state, origin, win)
  local edit = origin.edit
  local api = vim.api
  if state.reference_origin ~= origin or state.edit_state ~= edit or api.nvim_get_current_win() ~= win then return end
  state.reference_origin = nil
  local buf = api.nvim_win_get_buf(win)
  if buf == edit.buf then return end
  local pos = api.nvim_win_get_cursor(win)
  if buf == state.facade_buf and pos[1] > edit.start_line and pos[1] <= edit.end_line + 1 then
    if api.nvim_win_get_buf(edit.win) ~= edit.buf then api.nvim_win_set_buf(edit.win, edit.buf) end
    api.nvim_set_current_win(edit.win)
    api.nvim_win_set_cursor(edit.win, { pos[1] - edit.start_line, pos[2] })
  else
    require('ipynb.edit').close(state)
    if win == edit.win and api.nvim_win_is_valid(edit.parent_win) then
      api.nvim_win_set_buf(edit.parent_win, buf)
      api.nvim_win_set_cursor(edit.parent_win, pos)
    end
  end
end

function M.setup_keys(state)
  local edit = state.edit_state
  for _, key in ipairs({ 'gr', 'grr' }) do
    local mapping = vim.api.nvim_win_call(edit.parent_win, function()
      return vim.fn.maparg(key, 'n', false, true)
    end)
    if mapping.lhs then
      vim.keymap.set('n', key, function()
        M.from_notebook(state, function() vim.cmd.normal({ args = { key } }) end)
      end, { buffer = edit.buf, desc = mapping.desc, nowait = mapping.nowait == 1, silent = mapping.silent == 1 })
    end
  end
end

return M
