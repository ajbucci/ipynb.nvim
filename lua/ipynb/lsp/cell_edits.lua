-- Apply validated cell replacements as one notebook undo step.
local M = {}
local api = vim.api
local cells = require('ipynb.cells')

function M.apply(state, updates)
  if not next(updates) then return end
  local buf = state.facade_buf
  local ranges = {}
  for i in pairs(updates) do
    local first, last = cells.get_content_range(state, i)
    assert(first and last, 'Notebook cell markers changed')
    ranges[i] = { first, last + 1 }
  end
  local modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  local ok, err = pcall(api.nvim_buf_call, buf, function()
    -- Start a new undo block, then join the remaining cell edits to it.
    vim.cmd('let &undolevels = &undolevels')
    local changed = false
    for i = #state.cells, 1, -1 do
      local lines = updates[i]
      if lines then
        if changed then vim.cmd('undojoin') end
        api.nvim_buf_set_lines(buf, ranges[i][1], ranges[i][2], true, lines)
        state.cells[i].source = table.concat(lines, '\n')
        changed = true
      end
    end
  end)
  vim.bo[buf].modifiable = modifiable
  if not ok then error(err) end
  cells.place_markers(state)
  require('ipynb.edit').refresh_after_cell_edits(state, updates)
  require('ipynb.lsp.shadow').refresh_shadow(state)
  require('ipynb.visuals').render_all(state)
  require('ipynb.lsp.diagnostics').refresh_facade_diagnostics(state)
end

return M
