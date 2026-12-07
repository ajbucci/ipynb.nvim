-- Cell boundary tests for ipynb.nvim
-- Run with: nvim --headless -u tests/minimal_init.lua -l tests/test_cells.lua

local h = require('tests.helpers')

print('')
print(string.rep('=', 60))
print('Running cell boundary tests')
print(string.rep('=', 60))
print('')

h.run_test('completed_run_duration_appears_in_cell_header', function()
  h.open_notebook('three_cells.ipynb')
  local state = h.get_state()
  local visuals = require('ipynb.visuals')
  local function header()
    local row = h.get_all_cell_ranges()[1].start
    local ns = vim.api.nvim_get_namespaces().notebook_visuals
    local marks = vim.api.nvim_buf_get_extmarks(state.facade_buf, ns, {row, 0}, {row, -1}, {details = true})
    for _, mark in ipairs(marks) do
      if mark[4].virt_text then
        return table.concat(vim.tbl_map(function(part) return part[1] end, mark[4].virt_text))
      end
    end
    error('Missing cell header')
  end

  state.cells[1].execution_count = 3
  state.cells[1].execution_duration_ms = 1250
  visuals.render_all(state)
  assert(header():find('[3] 1.25 s', 1, true))
  state.cells[1].execution_duration_ms = 12
  visuals.render_all(state)
  assert(header():find('[3] 12 ms', 1, true))
  state.cells[1].execution_duration_ms = nil
  visuals.render_all(state)
  assert(not header():find('[3] ', 1, true))

  h.enter_cell(2)
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(win)
  local changed = vim.api.nvim_buf_get_changedtick(buf)
  local mode = vim.api.nvim_get_mode().mode
  local cell = state.cells[1]
  state.kernel = { pending_cells = { [cell.id] = { started_ns = vim.uv.hrtime() - 2e9 } } }
  cell.execution_state = 'busy'
  visuals.render_all(state, { 1 }, true)
  assert(header():find(' 2 s]', 1, true))
  h.assert_eq(vim.api.nvim_get_current_win(), win)
  h.assert_eq(vim.api.nvim_get_current_buf(), buf)
  h.assert_eq(vim.api.nvim_get_mode().mode, mode)
  assert(vim.deep_equal(vim.api.nvim_win_get_cursor(win), cursor))
  h.assert_eq(vim.api.nvim_buf_get_changedtick(buf), changed)
  state.kernel = nil
  h.exit_cell()
end)

--------------------------------------------------------------------------------
-- Test: Extmark positions after single cell edit
-- Edit cell 2 of 3, adding lines.
-- Expected: All cell boundaries remain correct.
--------------------------------------------------------------------------------
h.run_test('cell_boundaries_after_edit', function()
  h.open_notebook('three_cells.ipynb')

  local initial_ranges = h.get_all_cell_ranges()
  h.assert_eq(#initial_ranges, 3, 'Should have 3 cells')

  -- Record initial values
  local cell1_end = initial_ranges[1]['end']
  local cell2_start = initial_ranges[2].start
  local cell2_end = initial_ranges[2]['end']
  local cell3_start = initial_ranges[3].start
  local cell3_end = initial_ranges[3]['end']

  -- Add a line to cell 2 using direct buffer manipulation
  h.enter_cell(2)
  h.append_line_to_edit('new line')
  h.exit_cell()

  local updated_ranges = h.get_all_cell_ranges()

  -- Cell 1 should be unchanged
  h.assert_eq(updated_ranges[1].start, initial_ranges[1].start, 'Cell 1 start unchanged')
  h.assert_eq(updated_ranges[1]['end'], cell1_end, 'Cell 1 end unchanged')

  -- Cell 2 start should be unchanged, end should be 1 line later
  h.assert_eq(updated_ranges[2].start, cell2_start, 'Cell 2 start unchanged')
  h.assert_eq(updated_ranges[2]['end'], cell2_end + 1, 'Cell 2 end shifted by 1')

  -- Cell 3 should be shifted down by 1
  h.assert_eq(updated_ranges[3].start, cell3_start + 1, 'Cell 3 start shifted by 1')
  h.assert_eq(updated_ranges[3]['end'], cell3_end + 1, 'Cell 3 end shifted by 1')
end)

--------------------------------------------------------------------------------
-- Test: get_cell_at_line accuracy
-- Query cell index at various line positions.
-- Expected: Correct cell index for each position.
--------------------------------------------------------------------------------
h.run_test('get_cell_at_line_accuracy', function()
  h.open_notebook('three_cells.ipynb')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')
  local ranges = h.get_all_cell_ranges()

  -- Test at each cell's content region
  for i, range in ipairs(ranges) do
    -- Test at content start
    local idx_at_start = cells_mod.get_cell_at_line(state, range.content_start)
    h.assert_eq(idx_at_start, i, string.format('Cell %d content_start should map to cell %d', i, i))

    -- Test at content end
    local idx_at_end = cells_mod.get_cell_at_line(state, range.content_end)
    h.assert_eq(idx_at_end, i, string.format('Cell %d content_end should map to cell %d', i, i))

    -- Test at cell start marker
    local idx_at_marker = cells_mod.get_cell_at_line(state, range.start)
    h.assert_eq(idx_at_marker, i, string.format('Cell %d start marker should map to cell %d', i, i))
  end
end)

--------------------------------------------------------------------------------
-- Test: Content range vs full range
-- Get content range excludes markers.
-- Expected: Content range is 2 lines smaller than full range.
--------------------------------------------------------------------------------
h.run_test('content_vs_full_range', function()
  h.open_notebook('simple.ipynb')

  local cells_mod = require('ipynb.cells')
  local state = h.get_state()

  for i = 1, #state.cells do
    local full_start, full_end = cells_mod.get_cell_range(state, i)
    local content_start, content_end = cells_mod.get_content_range(state, i)

    h.assert_eq(content_start, full_start + 1,
      string.format('Cell %d: content starts after start marker', i))
    h.assert_eq(content_end, full_end - 1,
      string.format('Cell %d: content ends before end marker', i))
  end
end)

--------------------------------------------------------------------------------
-- Test: Cell boundaries preserved through edit + undo
-- Make edit, undo, verify boundaries match original.
--------------------------------------------------------------------------------
h.run_test('boundaries_preserved_through_undo', function()
  h.open_notebook('three_cells.ipynb')

  local initial_ranges = h.get_all_cell_ranges()
  local state = h.get_state()
  local initial_count = #state.cells

  -- Make an edit to cell 2
  h.enter_cell(2)
  h.append_line_to_edit('extra line')
  h.exit_cell()

  -- Verify cell count unchanged (just content changed)
  state = h.get_state()
  h.assert_eq(#state.cells, initial_count, 'Cell count should be unchanged after edit')

  -- Undo the edit
  h.undo()
  vim.wait(50)

  -- Should still have same number of cells
  state = h.get_state()
  h.assert_eq(#state.cells, initial_count, 'Cell count should be unchanged after undo')

  -- Verify ranges are restored
  local restored_ranges = h.get_all_cell_ranges()
  h.assert_eq(#restored_ranges, #initial_ranges, 'Should have same number of cell ranges')

  -- Check each range matches original
  for i, orig in ipairs(initial_ranges) do
    h.assert_eq(restored_ranges[i].start, orig.start,
      string.format('Cell %d start should be restored', i))
    h.assert_eq(restored_ranges[i]['end'], orig['end'],
      string.format('Cell %d end should be restored', i))
  end
end)

--------------------------------------------------------------------------------
-- Test: Shadow and facade line changes are in sync
-- After edits, shadow and facade change by the same amount.
-- Note: Facade may have trailing blank line that shadow doesn't have.
--------------------------------------------------------------------------------
h.run_test('shadow_facade_line_sync', function()
  h.open_notebook('simple.ipynb')

  -- Record initial state
  local initial_facade = h.get_facade_line_count()
  local initial_shadow = h.get_shadow_line_count()

  -- After adding lines - both should grow by same amount
  h.enter_cell(1)

  local facade_before = h.get_facade_line_count()
  local shadow_before = h.get_shadow_line_count()

  -- Add 2 lines using direct buffer manipulation
  h.append_line_to_edit('new line 1')
  h.append_line_to_edit('new line 2')

  local facade_after = h.get_facade_line_count()
  local shadow_after = h.get_shadow_line_count()

  local facade_growth = facade_after - facade_before
  local shadow_growth = shadow_after - shadow_before

  h.assert_eq(facade_growth, shadow_growth,
    string.format('Adding lines: facade grew by %d, shadow grew by %d', facade_growth, shadow_growth))

  h.exit_cell()

  -- After edit session, verify both buffers changed consistently
  local final_facade = h.get_facade_line_count()
  local final_shadow = h.get_shadow_line_count()

  h.assert_eq(final_facade - initial_facade, final_shadow - initial_shadow,
    'Total change should be same for facade and shadow')
end)

--------------------------------------------------------------------------------
-- Test: Edit overlay height tracks wrapped display height
-- With wrap enabled, a single logical line can occupy multiple screen rows.
-- Expected: the edit float grows to fully cover the wrapped facade content.
--------------------------------------------------------------------------------
h.run_test('edit_overlay_matches_wrapped_height', function()
  if not vim.api.nvim_win_text_height then
    return
  end

  h.open_notebook('mixed.ipynb')
  vim.wo[0].wrap = true

  h.enter_cell(3)

  local state = h.get_state()
  local edit = state.edit_state
  local long_line = table.concat({
    'This is a very long markdown line that should wrap several times in the',
    'facade window so the edit overlay has to account for rendered screen rows,',
    'not just the underlying buffer line count.',
  }, ' ')

  vim.api.nvim_buf_set_lines(edit.buf, 0, -1, false, { long_line })
  vim.api.nvim_exec_autocmds('TextChanged', { buffer = edit.buf })
  vim.wait(50)

  state = h.get_state()
  edit = state.edit_state

  local facade_height = vim.api.nvim_win_text_height(edit.parent_win, {
    start_row = edit.start_line,
    end_row = edit.end_line,
  }).all
  local edit_height = vim.api.nvim_win_get_height(edit.win)

  h.assert_true(vim.wo[edit.win].wrap, 'Edit overlay should inherit wrap from the facade window')
  h.assert_true(facade_height > 1, 'Fixture line should wrap to multiple screen rows')
  h.assert_eq(edit_height, facade_height,
    string.format('Edit overlay height (%d) should match wrapped facade height (%d)', edit_height, facade_height))
end)

h.run_test('edit_overlay_tracks_output_arriving_above_it', function()
  local state = h.open_notebook('three_cells.ipynb')
  h.enter_cell(3)
  local edit = state.edit_state
  local api = vim.api
  local output = require('ipynb.output')
  local images = require('ipynb.images')
  local cursor = { 2, 2 }
  api.nvim_win_set_cursor(edit.win, cursor)
  api.nvim_exec_autocmds('CursorMoved', { buffer = edit.buf })
  vim.wait(20)
  local tick = api.nvim_buf_get_changedtick(edit.buf)
  local supports, render = images.supports_placeholders, images.get_image_virt_lines
  -- Substitute the terminal upload only. Use the real output extmark and editor.
  images.supports_placeholders = function() return true end
  local rows = 3
  images.get_image_virt_lines = function()
    local lines = {}
    for i = 1, rows do lines[i] = { { 'image row', 'Normal' } } end
    return lines, rows
  end
  local function check_alignment()
    assert(vim.wait(500, function()
      vim.cmd.redraw()
      local pos = vim.fn.screenpos(edit.parent_win, edit.start_line + 1, 1)
      return pos.row > 0 and api.nvim_win_get_position(edit.win)[1] + 1 == pos.row
    end), 'Edit float should follow the notebook text as output changes height')
    h.assert_eq(api.nvim_get_current_win(), edit.win)
    h.assert_true(state.edit_state == edit)
    h.assert_true(vim.deep_equal(api.nvim_win_get_cursor(edit.win), cursor), 'Edit cursor moved')
    h.assert_eq(api.nvim_buf_get_changedtick(edit.buf), tick, 'Edit text changed')
  end
  local ok, err = xpcall(function()
    state.cells[2].outputs = { { output_type = 'display_data', data = { ['image/png'] = 'stub' } } }
    output.render_outputs(state, 2)
    check_alignment()
    rows = api.nvim_win_get_height(edit.parent_win) + 5
    output.render_outputs(state, 2)
    check_alignment()
    output.clear_outputs(state, 2)
    check_alignment()
  end, debug.traceback)
  images.supports_placeholders, images.get_image_virt_lines = supports, render
  assert(ok, err)
  h.exit_cell()
end)

-- Open a tall cell with three rows visible, then scroll the notebook through
-- it. Assert both the screen placement and which edit-buffer line is on top.
h.run_test('edit_overlay_follows_notebook_viewport', function()
  local state = h.open_notebook('three_cells.ipynb')
  local parent = vim.api.nvim_get_current_win()
  vim.wo[parent].scrolloff = 0
  vim.wo[parent].foldenable = false
  local height = vim.api.nvim_win_get_height(parent)
  for cell = 1, 2 do
    h.enter_cell(cell)
    local lines = {}
    for i = 1, height * 2 do lines[i] = ('x = %d'):format(i) end
    local buf = state.edit_state.buf
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_exec_autocmds('TextChanged', { buffer = buf })
    h.exit_cell()
  end

  local start = require('ipynb.cells').get_content_range(state, 2)
  local topline = start + 1 - (height - 3)
  vim.api.nvim_win_set_cursor(parent, { start + 1, 0 })
  vim.fn.winrestview({ topline = topline })
  vim.cmd.redraw()
  local edit_mod = require('ipynb.edit')
  edit_mod.open(state)
  local edit = state.edit_state
  local function top(win)
    return vim.api.nvim_win_call(win, vim.fn.winsaveview).topline
  end
  local function check_geometry(row, rows, first_line)
    local geometry = vim.api.nvim_win_get_config(edit.win)
    h.assert_eq(geometry.row, row, 'Overlay should begin at the visible content')
    h.assert_eq(geometry.height, rows, 'Overlay should fit the visible content')
    h.assert_eq(top(edit.win), first_line, 'Overlay should show the corresponding cell line')
  end

  h.assert_eq(top(parent), topline, 'Opening the editor should preserve the notebook viewport')
  check_geometry(height - 3, 3, 1)
  local scroll = vim.api.nvim_replace_termcodes('3<C-e>', true, false, true)
  vim.api.nvim_feedkeys(scroll, 'mx', false)
  h.assert_eq(top(parent), topline + 3, 'Scrolling the editor should scroll the notebook')
  check_geometry(height - 6, 6, 1)

  -- Move deep enough into the cell that its first content line is offscreen.
  vim.api.nvim_win_set_cursor(edit.win, { height * 2 - 1, 0 })
  vim.api.nvim_exec_autocmds('CursorMoved', { buffer = edit.buf })
  h.assert_true(vim.wait(1000, function() return top(parent) > start + 1 end),
    'Moving the edit cursor beyond the viewport should scroll the notebook')
  local first_line = top(parent) - start
  local rows = math.min(height, height * 2 - first_line + 1)
  check_geometry(0, rows, first_line)
  vim.api.nvim_exec_autocmds('DiagnosticChanged', { buffer = state.facade_buf })
  vim.wait(30)
  check_geometry(0, rows, first_line)

  -- Re-entering a top-clipped cell should preserve the same slice.
  edit_mod.close(state)
  edit_mod.open(state)
  edit = state.edit_state
  check_geometry(0, rows, first_line)
  h.exit_cell()
end)

h.run_test('return_to_notebook_split_finishes_pending_edit', function()
  local path = vim.fn.tempname() .. '.ipynb'
  vim.fn.writefile(vim.fn.readfile(h.fixture_path('three_cells.ipynb'), 'b'), path, 'b')
  local state = h.open_notebook_path(path)
  local destination = vim.api.nvim_get_current_win()
  vim.cmd('vsplit')
  h.enter_cell(2)
  local edit = state.edit_state
  local lines = { 'x = 4', 'y = 5', 'print(x + y)' }
  vim.api.nvim_buf_set_lines(edit.buf, 0, -1, false, lines)
  -- Switch before TextChanged can run.
  vim.api.nvim_set_current_win(destination)
  h.assert_true(state.edit_state == nil, 'Entering another view of this notebook should end the edit')
  h.assert_false(vim.api.nvim_win_is_valid(edit.win), 'The edit float should close')
  h.assert_false(vim.bo[state.facade_buf].modifiable, 'The notebook should be locked')
  h.assert_eq(vim.api.nvim_get_current_win(), destination, 'Keep focus in the selected split')
  local expected = table.concat(lines, '\n')
  h.assert_eq(table.concat(vim.api.nvim_buf_get_lines(state.shadow_buf, edit.start_line,
    edit.start_line + #lines, false), '\n'), expected, 'Shadow should include the pending edit')
  vim.cmd.write()
  -- Let Neovim finish LSP detach callbacks before wiping their buffers.
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = state.shadow_buf })) do
    client:stop(true)
  end
  vim.wait(1000, function() return #vim.lsp.get_clients({ bufnr = state.shadow_buf }) == 0 end)
  vim.api.nvim_buf_delete(state.facade_buf, { force = true })
  local reopened = h.open_notebook_path(path)
  h.assert_eq(reopened.cells[2].source, expected, 'Save and reopen should preserve the entire cell')
  h.assert_eq(reopened.cells[3].source, '# Cell 3\nc = 3', 'Following cell should remain intact')

  -- The reopened notebook can reuse its hidden edit buffer and mappings.
  vim.cmd('vsplit')
  local origin = vim.api.nvim_get_current_win()
  h.enter_cell(2)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'mx', false)
  h.assert_true(reopened.edit_state == nil, 'Escape should finish the current edit')
  h.assert_eq(vim.api.nvim_get_current_win(), origin, 'Escape should return to the originating split')
end)

h.run_test('hover_focus_preserves_edit_until_return_to_parent', function()
  local state = h.open_notebook('three_cells.ipynb')
  h.enter_cell(1)
  local edit = state.edit_state
  local undo_before = vim.api.nvim_buf_call(state.facade_buf, vim.fn.undotree).seq_last
  local _, hover = vim.lsp.util.open_floating_preview({ 'Cell documentation' }, 'markdown', {})
  vim.api.nvim_set_current_win(hover)
  vim.wait(30)
  h.assert_true(state.edit_state == edit, 'A focused hover should keep the edit active')
  vim.api.nvim_set_current_win(edit.parent_win)
  h.assert_true(state.edit_state == nil, 'Returning to the parent should end the edit')
  h.assert_eq(vim.api.nvim_buf_call(state.facade_buf, vim.fn.undotree).seq_last, undo_before,
    'Leaving an unchanged cell should preserve undo history')
end)

--------------------------------------------------------------------------------
-- Test: Edit overlay width tracks parent window resizing
-- Creating a split shrinks the parent notebook window.
-- Expected: the overlay width updates instead of spilling into the neighbor.
--------------------------------------------------------------------------------
h.run_test('edit_overlay_resizes_with_parent_window', function()
  h.open_notebook('mixed.ipynb')
  vim.cmd('vsplit')
  h.enter_cell(1)

  local state = h.get_state()
  local facade_buf = state.facade_buf
  local edit = state.edit_state
  local initial_width = vim.api.nvim_win_get_config(edit.win).width

  vim.api.nvim_win_set_width(edit.parent_win, math.floor(initial_width / 2))
  vim.api.nvim_exec_autocmds('WinResized', {})

  local resized = vim.wait(1000, function()
    local current_state = require('ipynb.state').get_by_facade(facade_buf)
    local current_edit = current_state and current_state.edit_state
    if not current_edit or not vim.api.nvim_win_is_valid(current_edit.win) then
      return false
    end

    local current_parent_width = vim.api.nvim_win_get_width(current_edit.parent_win)
    local current_textoff = (vim.fn.getwininfo(current_edit.parent_win)[1] or {}).textoff or 0
    local current_expected_width = math.max(current_parent_width - current_textoff, 1)
    return vim.api.nvim_win_get_config(current_edit.win).width == current_expected_width
  end, 10)

  state = require('ipynb.state').get_by_facade(facade_buf)
  edit = state.edit_state

  local parent_width = vim.api.nvim_win_get_width(edit.parent_win)
  local textoff = (vim.fn.getwininfo(edit.parent_win)[1] or {}).textoff or 0
  local expected_width = math.max(parent_width - textoff, 1)
  local edit_width = vim.api.nvim_win_get_config(edit.win).width

  h.assert_true(parent_width < initial_width, 'Parent window should shrink after creating a split')
  h.assert_true(resized, 'Edit overlay should eventually match the resized parent text width')
  h.assert_eq(edit_width, expected_width,
    string.format('Edit overlay width (%d) should match parent text width (%d)', edit_width, expected_width))
end)

--------------------------------------------------------------------------------
-- Test: Edit overlay closes if the parent window switches to another buffer
-- Opening another file in the same window should not leave the notebook cell visible.
-- Expected: the edit float closes as soon as the parent window stops showing the facade.
--------------------------------------------------------------------------------
h.run_test('edit_overlay_closes_on_parent_buffer_switch', function()
  h.open_notebook('mixed.ipynb')
  h.enter_cell(1)

  local state = h.get_state()
  local facade_buf = state.facade_buf
  local edit = state.edit_state

  local foreign = vim.api.nvim_create_buf(true, true)
  vim.api.nvim_buf_set_lines(foreign, 0, -1, false, { 'a,b,c', '1,2,3' })
  vim.bo[foreign].filetype = 'csv'
  vim.api.nvim_win_set_buf(edit.parent_win, foreign)
  vim.wait(50)

  state = require('ipynb.state').get_by_facade(facade_buf)
  h.assert_true(state ~= nil, 'Notebook state should persist while the facade buffer is hidden')
  h.assert_true(state.edit_state == nil, 'Edit state should close when the parent window switches away')
  h.assert_false(vim.api.nvim_win_is_valid(edit.win), 'Edit float should close when the parent window switches away')
end)

--------------------------------------------------------------------------------
-- Test: Execute-and-next advances through non-code cells
-- Markdown and raw cells are not executable, but should not block navigation.
--------------------------------------------------------------------------------
h.run_test('execute_and_next_advances_through_non_code_cells', function()
  h.open_notebook('mixed.ipynb')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')
  local keymaps = require('ipynb.keymaps')

  local function goto_cell(cell_idx)
    local content_start = cells_mod.get_content_range(state, cell_idx)
    vim.api.nvim_win_set_cursor(0, { content_start + 1, 0 })
  end

  local function current_cell_idx()
    local cursor_line = vim.api.nvim_win_get_cursor(0)[1] - 1
    return cells_mod.get_cell_at_line(state, cursor_line)
  end

  h.assert_eq(state.cells[1].type, 'markdown')
  goto_cell(1)
  keymaps.execute_and_next(state)
  h.assert_eq(current_cell_idx(), 2, 'Execute-and-next should advance past Markdown cells')

  state.cells[3].type = 'raw'
  goto_cell(3)
  keymaps.execute_and_next(state)
  h.assert_eq(current_cell_idx(), 4, 'Execute-and-next should advance past Raw cells')
end)

--------------------------------------------------------------------------------
-- Test: Cell count matches facade parsing
-- Number of cells in state matches what jupytext_to_cells would return.
--------------------------------------------------------------------------------
h.run_test('cell_count_consistency', function()
  h.open_notebook('mixed.ipynb')

  local state = h.get_state()
  local io_mod = require('ipynb.io')

  -- Get lines from facade
  local lines = vim.api.nvim_buf_get_lines(state.facade_buf, 0, -1, false)

  -- Parse them again
  local parsed_cells = io_mod.jupytext_to_cells(lines)

  h.assert_eq(#state.cells, #parsed_cells,
    'State cells count should match re-parsed cells count')
end)

--------------------------------------------------------------------------------
-- Test: Mixed cell types have correct boundaries
-- Markdown and code cells both tracked correctly.
--------------------------------------------------------------------------------
h.run_test('mixed_cell_type_boundaries', function()
  h.open_notebook('mixed.ipynb')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Verify each cell has valid boundaries
  for i, cell in ipairs(state.cells) do
    local start_line, end_line = cells_mod.get_cell_range(state, i)
    local content_start, content_end = cells_mod.get_content_range(state, i)

    h.assert_true(start_line ~= nil, string.format('Cell %d should have start_line', i))
    h.assert_true(end_line ~= nil, string.format('Cell %d should have end_line', i))
    h.assert_true(start_line < end_line,
      string.format('Cell %d: start (%d) should be before end (%d)', i, start_line, end_line))
    h.assert_true(content_start >= start_line,
      string.format('Cell %d: content_start should be >= start', i))
    h.assert_true(content_end <= end_line,
      string.format('Cell %d: content_end should be <= end', i))
  end

  -- Verify cell types
  h.assert_eq(state.cells[1].type, 'markdown', 'Cell 1 should be markdown')
  h.assert_eq(state.cells[2].type, 'code', 'Cell 2 should be code')
  h.assert_eq(state.cells[3].type, 'markdown', 'Cell 3 should be markdown')
  h.assert_eq(state.cells[4].type, 'code', 'Cell 4 should be code')
end)

--------------------------------------------------------------------------------
-- Print summary and exit
--------------------------------------------------------------------------------
local success = h.summary()
if success then
  vim.cmd('qa!')
else
  -- Exit with error code
  vim.cmd('cquit 1')
end
