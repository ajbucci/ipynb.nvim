-- Stage a WorkspaceEdit in protocol order without changing the live notebook.
local M = {}
local api = vim.api
local cells = require('ipynb.cells')

function M.stage(state, doc, workspace, client, scratch, updates)
  local staged = {}
  if doc.cell then
    local source = state.cells[doc.cell].source
    if doc.synthetic_eol then source = source .. '\n' end
    staged[doc.cell] = vim.split(source, '\n', { plain = true })
  end

  local function apply_batch(uri, edits)
    assert(uri == doc.uri, 'Action targets a different document')
    local ranges = {}
    if doc.cell then
      ranges[1] = { index = doc.cell, first = 0, last = #staged[doc.cell] - 1 }
    else
      -- Earlier TextDocumentEdits may have moved the following cells.
      local shift = 0
      for i, cell in ipairs(state.cells) do
        local first, last = cells.get_content_range(state, i)
        local count = staged[i] and #staged[i] or last - first + 1
        if cell.type == 'code' then
          table.insert(ranges, { index = i, first = first + shift, last = first + shift + count - 1 })
        end
        shift = shift + count - (last - first + 1)
      end
    end

    local grouped = {}
    for _, edit in ipairs(edits) do
      assert(not edit.annotationId, 'Annotated edits require a dedicated handler')
      local start, stop = edit.range.start, edit.range['end']
      local target
      for _, range in ipairs(ranges) do
        if start.line >= range.first and start.line <= range.last then
          target = range
          break
        end
      end
      assert(target and stop.line >= start.line and (stop.line <= target.last
        or (not doc.cell and stop.line == target.last + 1 and stop.character == 0)), 'Edit crosses a cell boundary')
      local relative = vim.deepcopy(edit)
      relative.range.start.line = start.line - target.first
      relative.range['end'].line = stop.line - target.first
      local i = target.index
      grouped[i] = grouped[i] or {}
      table.insert(grouped[i], relative)
    end

    for i, batch in pairs(grouped) do
      local lines = staged[i] or vim.split(state.cells[i].source, '\n', { plain = true })
      local boundary = '# ipynb cell boundary'
      if not doc.cell then table.insert(lines, boundary) end
      api.nvim_buf_set_lines(scratch, 0, -1, false, lines)
      vim.lsp.util.apply_text_edits(batch, scratch, client.offset_encoding)
      lines = api.nvim_buf_get_lines(scratch, 0, -1, false)
      if not doc.cell then
        assert(table.remove(lines) == boundary, 'Edit would remove a cell boundary')
      end
      staged[i] = #lines > 0 and lines or { '' }
    end
  end

  for uri, edits in pairs(workspace.changes or {}) do apply_batch(uri, edits) end
  for _, change in ipairs(workspace.documentChanges or {}) do
    assert(change.textDocument and change.edits, 'File operations exceed notebook scope')
    local version = change.textDocument.version
    assert(not version or version == vim.NIL or version == doc.version, 'Notebook document version changed')
    apply_batch(change.textDocument.uri, change.edits)
  end
  for i, lines in pairs(staged) do
    if doc.synthetic_eol and lines[#lines] == '' then table.remove(lines) end
    if #lines == 0 then lines = { '' } end
    if table.concat(lines, '\n') ~= state.cells[i].source then updates[i] = lines end
  end
end

return M
