-- LSP proxy tests for ipynb.nvim
-- Run with: nvim --headless -u tests/minimal_init.lua -l tests/test_lsp.lua
--
-- NOTE: These tests require a working LSP (pyright recommended).
-- If no LSP is available, tests will be skipped.

local h = require('tests.helpers')

print('')
print(string.rep('=', 60))
print('Running LSP proxy tests')
print(string.rep('=', 60))
print('')

local function preferred_lsp_name()
  local server = vim.env.IPYNB_TEST_LSP_SERVER
  if server and server ~= '' then
    return server
  end

  local lsp_bin = vim.env.IPYNB_TEST_LSP_BIN
  if not lsp_bin or lsp_bin == '' then
    return nil
  end

  local bin = vim.fs.basename(lsp_bin)
  if bin:match('basedpyright') then
    return 'basedpyright'
  end
  if bin:match('pyright') then
    return 'pyright'
  end

  return nil
end

-- Helper: Wait for the primary LSP to attach to shadow buffer.
-- Ruff tends to attach first, but these tests exercise navigation features that
-- require the type-checking server to be available as well.
local function wait_for_lsp(timeout_ms)
  timeout_ms = timeout_ms or 10000
  local state = h.get_state()
  if not state or not state.shadow_buf then
    return false
  end

  local preferred = preferred_lsp_name()
  local attached = vim.wait(timeout_ms, function()
    local clients = vim.lsp.get_clients({ bufnr = state.shadow_buf })
    if #clients == 0 then
      return false
    end

    if not preferred then
      return true
    end

    for _, client in ipairs(clients) do
      if client.name == preferred then
        return true
      end
    end

    return false
  end, 100)

  return attached
end

-- Helper: Check if LSP is available
local function lsp_available()
  h.open_notebook('lsp_test.ipynb')
  local has_lsp = wait_for_lsp(5000)
  h.close_all_notebooks()
  return has_lsp
end

-- Helper: check if any client supports a method
local function lsp_supports_method(state, method)
  local clients = vim.lsp.get_clients({ bufnr = state.shadow_buf })
  for _, client in ipairs(clients) do
    if client.supports_method then
      local ok = client:supports_method(method, { bufnr = state.shadow_buf })
      if ok then
        return true
      end
      if client:supports_method(method) then
        return true
      end
    end
  end
  return false
end

-- Check LSP availability once
local HAS_LSP = lsp_available()
if not HAS_LSP then
  print('  WARN: No LSP server found. LSP tests require:')
  print('        - basedpyright or pyright in PATH, OR')
  print('        - Mason with basedpyright or pyright installed')
  print('')
  print(string.rep('=', 60))
  print('Results: 0 passed, 0 failed (LSP tests skipped)')
  print(string.rep('=', 60))
  vim.cmd('qa!')
end

--------------------------------------------------------------------------------
-- Test: LSP clients available for facade buffer
-- When querying clients for facade buffer, should get shadow buffer's clients.
--------------------------------------------------------------------------------
h.run_test('lsp_clients_available_for_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()

  -- Query clients for facade buffer (our proxy should redirect to shadow)
  local facade_clients = vim.lsp.get_clients({ bufnr = state.facade_buf })
  local shadow_clients = vim.lsp.get_clients({ bufnr = state.shadow_buf })

  h.assert_true(#facade_clients > 0, 'Should get clients for facade buffer')
  h.assert_eq(#facade_clients, #shadow_clients,
    'Facade and shadow should have same number of clients')
end)

--------------------------------------------------------------------------------
-- Test: LSP clients available for edit buffer
-- When querying clients for edit buffer, should get shadow buffer's clients.
--------------------------------------------------------------------------------
h.run_test('lsp_clients_available_for_edit_buffer', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  h.enter_cell(1)
  local state = h.get_state()
  local edit_buf = h.get_edit_buf()

  -- Query clients for edit buffer
  local edit_clients = vim.lsp.get_clients({ bufnr = edit_buf })
  local shadow_clients = vim.lsp.get_clients({ bufnr = state.shadow_buf })

  h.assert_true(#edit_clients > 0, 'Should get clients for edit buffer')
  h.assert_eq(#edit_clients, #shadow_clients,
    'Edit and shadow should have same number of clients')

  h.exit_cell()
end)

--------------------------------------------------------------------------------
-- Test: Diagnostics appear in facade buffer
-- Code with error should show diagnostic in facade.
--------------------------------------------------------------------------------
h.run_test('diagnostics_in_facade', function()
  -- Create a notebook with an error
  local tests_dir = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
  local error_notebook = tests_dir .. '/fixtures/error_test.ipynb'

  -- Write error notebook
  local error_content = vim.json.encode({
    cells = {
      {
        cell_type = 'code',
        execution_count = vim.NIL,
        metadata = {},
        outputs = {},
        source = { 'undefined_variable_xyz' },
      },
    },
    metadata = {
      kernelspec = { display_name = 'Python 3', language = 'python', name = 'python3' },
      language_info = { name = 'python', version = '3.11.0' },
    },
    nbformat = 4,
    nbformat_minor = 5,
  })
  vim.fn.writefile({ error_content }, error_notebook)

  -- Open it
  vim.cmd('edit ' .. error_notebook)
  vim.wait(100)

  local state = h.get_state()
  h.assert_true(state ~= nil, 'Should have state')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  -- Wait for diagnostics (may take a moment)
  local has_diags = vim.wait(5000, function()
    local diags = vim.diagnostic.get(state.facade_buf)
    return #diags > 0
  end, 100)

  -- Clean up temp file
  vim.fn.delete(error_notebook)

  h.assert_true(has_diags, 'Should have diagnostics for undefined variable')
end)

--------------------------------------------------------------------------------
-- Test: Diagnostics appear in edit buffer
-- When editing cell with error, diagnostic should appear in edit buffer.
--------------------------------------------------------------------------------
h.run_test('diagnostics_in_edit_buffer', function()
  local tests_dir = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
  local error_notebook = tests_dir .. '/fixtures/error_test2.ipynb'

  local error_content = vim.json.encode({
    cells = {
      {
        cell_type = 'code',
        execution_count = vim.NIL,
        metadata = {},
        outputs = {},
        source = { 'another_undefined_var' },
      },
    },
    metadata = {
      kernelspec = { display_name = 'Python 3', language = 'python', name = 'python3' },
      language_info = { name = 'python', version = '3.11.0' },
    },
    nbformat = 4,
    nbformat_minor = 5,
  })
  vim.fn.writefile({ error_content }, error_notebook)

  vim.cmd('edit ' .. error_notebook)
  vim.wait(100)

  h.assert_true(wait_for_lsp(), 'LSP should attach')

  h.enter_cell(1)
  local edit_buf = h.get_edit_buf()

  -- Wait for diagnostics in edit buffer
  local has_diags = vim.wait(5000, function()
    local diags = vim.diagnostic.get(edit_buf)
    return #diags > 0
  end, 100)

  h.exit_cell()
  vim.fn.delete(error_notebook)

  h.assert_true(has_diags, 'Should have diagnostics in edit buffer')
end)

--------------------------------------------------------------------------------
-- Test: make_position_params uses shadow URI
-- When building LSP params from facade/edit buffer, URI should point to shadow.
--------------------------------------------------------------------------------
h.run_test('position_params_use_shadow_uri', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local shadow_uri = vim.uri_from_fname(state.shadow_path)

  -- Test from facade buffer
  vim.api.nvim_set_current_buf(state.facade_buf)
  local facade_params = vim.lsp.util.make_position_params()
  h.assert_eq(facade_params.textDocument.uri, shadow_uri,
    'Facade params should use shadow URI')

  -- Test from edit buffer
  h.enter_cell(1)
  local edit_params = vim.lsp.util.make_position_params()
  h.assert_eq(edit_params.textDocument.uri, shadow_uri,
    'Edit params should use shadow URI')
  h.exit_cell()
end)

--------------------------------------------------------------------------------
-- Test: buf_request redirects to shadow buffer
-- Requests on facade/edit buffer should go to shadow buffer.
--------------------------------------------------------------------------------
h.run_test('buf_request_redirects_to_shadow', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()

  -- Make a simple request (textDocument/documentSymbol)
  local got_response = false
  local response_err = nil

  vim.lsp.buf_request(state.facade_buf, 'textDocument/documentSymbol', {
    textDocument = { uri = vim.uri_from_fname(state.facade_path) },
  }, function(err, result)
    got_response = true
    response_err = err
  end)

  -- Wait for response
  vim.wait(5000, function() return got_response end, 100)

  h.assert_true(got_response, 'Should get response from buf_request')
  -- Note: err might be nil (success) or contain method not supported
  -- Either is fine - we just want to verify the request went through
end)

--------------------------------------------------------------------------------
-- Test: documentSymbol URIs rewritten to facade
--------------------------------------------------------------------------------
h.run_test('document_symbol_uris_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  if not lsp_supports_method(state, 'textDocument/documentSymbol') then
    print('  SKIP: documentSymbol not supported by LSP')
    return
  end

  local got_result = false
  local symbol_result = nil

  vim.lsp.buf_request(state.facade_buf, 'textDocument/documentSymbol', {
    textDocument = { uri = vim.uri_from_fname(state.facade_path) },
  }, function(err, result)
    got_result = true
    symbol_result = result
  end)

  vim.wait(5000, function() return got_result end, 100)

  h.assert_true(got_result, 'Should get documentSymbol response')
  h.assert_true(symbol_result ~= nil, 'DocumentSymbol result should not be nil')

  -- Ensure at least one symbol has facade URI
  local facade_uri = vim.uri_from_fname(state.facade_path)
  local found = false
  local function walk(obj)
    if type(obj) ~= 'table' then
      return
    end
    if obj.uri == facade_uri then
      found = true
      return
    end
    for _, v in pairs(obj) do
      if found then
        return
      end
      walk(v)
    end
  end
  walk(symbol_result)
  h.assert_true(found, 'DocumentSymbol URIs should be rewritten to facade')
end)

--------------------------------------------------------------------------------
-- Test: Go-to-definition (gd) from facade buffer
-- Position cursor on function call, request definition.
-- Expected: Get location pointing to the definition.
--------------------------------------------------------------------------------
h.run_test('goto_definition_from_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Cell 2 contains "result = hello()" - position cursor on "hello"
  local content_start, _ = cells_mod.get_content_range(state, 2)
  -- Line with "result = hello()" - position on 'h' of hello
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 9 })  -- "result = hello" -> col 9 is 'h'

  -- Make definition request
  local got_result = false
  local definition_result = nil

  local params = vim.lsp.util.make_position_params()
  vim.lsp.buf_request(state.facade_buf, 'textDocument/definition', params, function(err, result)
    got_result = true
    definition_result = result
  end)

  vim.wait(5000, function() return got_result end, 100)

  h.assert_true(got_result, 'Should get definition response')
  h.assert_true(definition_result ~= nil, 'Definition result should not be nil')

  -- Result should point to cell 1 where "def hello" is defined
  -- (line 0 or 1 in shadow buffer terms, which maps to cell 1 content)
  local locations = definition_result
  if locations and locations[1] then
    local loc = locations[1]
    local line = loc.range and loc.range.start and loc.range.start.line
    h.assert_true(line ~= nil, 'Definition should have line number')
    -- Definition should be in cell 1 (lines 1-2 in facade, 0-indexed: 1)
    h.assert_true(line <= 2, 'Definition should be in cell 1 area')
  end
end)

--------------------------------------------------------------------------------
-- Test: Go-to-definition (gd) from edit buffer
-- Enter cell, position cursor on function call, request definition.
--------------------------------------------------------------------------------
h.run_test('goto_definition_from_edit', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  -- Enter cell 2 which has "hello()"
  h.enter_cell(2)

  local state = h.get_state()
  local edit_buf = h.get_edit_buf()

  -- Position cursor on "hello" (col 9 in "result = hello()")
  vim.api.nvim_win_set_cursor(0, { 1, 9 })

  -- Make definition request from edit buffer
  local got_result = false
  local definition_result = nil

  local params = vim.lsp.util.make_position_params()
  vim.lsp.buf_request(edit_buf, 'textDocument/definition', params, function(err, result)
    got_result = true
    definition_result = result
  end)

  vim.wait(5000, function() return got_result end, 100)

  h.assert_true(got_result, 'Should get definition response from edit buffer')
  h.assert_true(definition_result ~= nil, 'Definition result should not be nil')

  h.exit_cell()
end)

--------------------------------------------------------------------------------
-- Test: Find references (gr) from facade buffer
-- Position cursor on function name, request references.
-- Expected: Get locations for both definition and usage.
--------------------------------------------------------------------------------
h.run_test('find_references_from_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Position cursor on "hello" in cell 1 (the definition)
  local content_start, _ = cells_mod.get_content_range(state, 1)
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 4 })  -- "def hello" -> col 4 is 'h'

  -- Make references request
  local got_result = false
  local references_result = nil

  local params = vim.lsp.util.make_position_params()
  params.context = { includeDeclaration = true }

  vim.lsp.buf_request(state.facade_buf, 'textDocument/references', params, function(err, result)
    got_result = true
    references_result = result
  end)

  vim.wait(5000, function() return got_result end, 100)

  h.assert_true(got_result, 'Should get references response')
  h.assert_true(references_result and #references_result >= 2, 'Expected definition and usage')
  local target = references_result[1]
  local item = vim.lsp.util.locations_to_items({ target }, 'utf-16')[1]
  h.assert_eq(item.filename, vim.api.nvim_buf_get_name(state.facade_buf), 'Picker should name the notebook')
  h.assert_eq(vim.uri_to_bufnr(target.uri), state.facade_buf)
  local row = target.range.start.line + 1
  h.assert_true(item.text:find('hello', 1, true) ~= nil, 'Picker should contain the referenced source line')

  -- A buffer-based picker caches the ID, hides its preview for zero matches,
  -- then shows the same ID again when the filter is cleared.
  local buf = vim.uri_to_bufnr(target.uri)
  for _ = 1, 2 do
    local preview = vim.api.nvim_open_win(buf, false, {
      relative = 'editor', row = 0, col = 0, width = 30, height = 3, style = 'minimal',
    })
    h.assert_eq(vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1], item.text)
    vim.api.nvim_win_close(preview, true)
  end
  vim.cmd('split')
  local destination = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(destination, buf)
  vim.api.nvim_win_set_cursor(destination, { row, target.range.start.character })
  h.assert_true(vim.wait(1000, function() return vim.api.nvim_win_get_buf(destination) == state.facade_buf end))
  h.assert_true(vim.deep_equal(vim.api.nvim_win_get_cursor(destination), { row, target.range.start.character }))
  vim.api.nvim_win_close(destination, true)
end)

--------------------------------------------------------------------------------
-- Test: Find references (gr) from edit buffer
-- Enter cell, position cursor, request references.
--------------------------------------------------------------------------------
h.run_test('find_references_from_edit', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  -- Enter cell 1 which has "def hello"
  h.enter_cell(1)

  local edit_buf = h.get_edit_buf()

  -- Position cursor on "hello"
  vim.api.nvim_win_set_cursor(0, { 1, 4 })

  -- Make references request
  local got_result = false
  local references_result = nil

  local params = vim.lsp.util.make_position_params()
  params.context = { includeDeclaration = true }

  vim.lsp.buf_request(edit_buf, 'textDocument/references', params, function(err, result)
    got_result = true
    references_result = result
  end)

  vim.wait(5000, function() return got_result end, 100)

  h.assert_true(got_result, 'Should get references response from edit buffer')
  h.assert_true(references_result and #references_result >= 2, 'Expected definition and usage')
  local state = h.get_state()
  local definition, usage
  for _, location in ipairs(references_result) do
    h.assert_eq(location.uri, vim.uri_from_bufnr(state.facade_buf))
    if location.range.start.character == 4 then definition = location else usage = location end
  end
  h.assert_true(definition and usage, 'Expected references in both fixture cells')
  local origin = state.edit_state
  local preview = vim.api.nvim_open_win(state.facade_buf, true, {
    relative = 'editor', row = 0, col = 0, width = 30, height = 3, style = 'minimal',
  })
  vim.api.nvim_win_close(preview, true)
  h.assert_eq(state.edit_state, origin, 'Previewing the notebook should preserve the cell editor')
  h.assert_eq(vim.api.nvim_get_current_win(), origin.win)
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.lsp.util.show_document(definition, 'utf-16', { focus = true })
  h.assert_true(vim.wait(1000, function()
    return vim.api.nvim_get_current_buf() == edit_buf and vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 1, 4 })
  end), 'Same-cell selection should focus the original editor at the reference')

  h.assert_eq(vim.api.nvim_get_current_win(), origin.win, 'Keep the original cell window on a same-cell jump')

  local replies = vim.lsp.buf_request_sync(edit_buf, 'textDocument/references', params, 5000)
  h.assert_true(replies and next(replies), 'Second lookup should complete')
  -- Filename-based pickers run :edit and then position the cursor.
  vim.cmd.edit(vim.fn.fnameescape(vim.api.nvim_buf_get_name(state.facade_buf)))
  vim.api.nvim_win_set_cursor(0, { definition.range.start.line + 1, definition.range.start.character })
  h.assert_true(vim.wait(1000, function()
    return vim.api.nvim_get_current_buf() == edit_buf and vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 1, 4 })
  end), 'A filename jump within the same cell should resume editing')

  h.assert_eq(vim.api.nvim_get_current_win(), origin.win, 'Filename-based jumps should also retain the window')

  replies = vim.lsp.buf_request_sync(edit_buf, 'textDocument/references', params, 5000)
  h.assert_true(replies and next(replies), 'Cross-cell lookup should complete')
  vim.lsp.util.show_document(usage, 'utf-16', { focus = true })
  h.assert_true(vim.wait(1000, function()
    return vim.api.nvim_get_current_buf() == state.facade_buf and not state.edit_state
  end), 'Cross-cell selection should focus the notebook')
  h.assert_true(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { usage.range.start.line + 1, usage.range.start.character }))
end)

h.run_test('reference_mapping_runs_from_notebook_and_keeps_cell_window', function()
  h.open_notebook('lsp_test.ipynb')
  local state = h.get_state()
  local seen
  vim.keymap.set('n', 'gr', function()
    seen = { vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0) }
  end, { buffer = state.facade_buf })
  h.enter_cell(2)
  local edit = state.edit_state
  vim.api.nvim_win_set_cursor(edit.win, { 1, 4 })
  vim.cmd.normal({ args = { 'gr' } })
  h.assert_true(vim.deep_equal(seen, { state.facade_buf, edit.parent_win, { edit.start_line + 1, 4 } }),
    'The configured notebook mapping should see the absolute notebook cursor')
  h.assert_eq(vim.api.nvim_get_current_win(), edit.win, 'A lookup without a jump should retain focus')
  h.assert_eq(state.edit_state, edit)
end)

h.run_test('references_hide_internal_buffers_and_keep_notebook_rows', function()
  local function open_copy(name)
    local path = vim.fn.tempname() .. name .. '.ipynb'
    vim.fn.writefile(vim.fn.readfile(h.fixture_path('lsp_test.ipynb')), path)
    return h.open_notebook_path(path)
  end
  local other = open_copy('other')
  h.enter_cell(1)
  local hidden_editor = vim.uri_from_bufnr(h.get_edit_buf())
  h.exit_cell()
  local state = open_copy('my # notebook')
  h.enter_cell(2)
  local notebook = vim.uri_from_bufnr(state.facade_buf)
  local function location(uri, row)
    return { uri = uri, range = { start = { line = row, character = 3 }, ['end'] = { line = row, character = 7 } } }
  end
  local library = location('file:///library/axes.py', 1532)
  local other_cell = location('file:///unopened.ipynb#0', 14)
  local refs = {
    location(notebook .. '#0', 14), library, location(vim.uri_from_fname(state.shadow_path), 21),
    location(vim.uri_from_bufnr(h.get_edit_buf()), 14), location(hidden_editor, 1),
    location(vim.uri_from_fname(other.shadow_path), 8), other_cell,
  }
  local result = require('ipynb.lsp.uri').rewrite_result_uris(refs, state, 'textDocument/references')
  h.assert_true(vim.deep_equal(result, {
    library, location(notebook, 21), location(vim.uri_from_bufnr(other.facade_buf), 8), other_cell,
  }), 'Only notebook rows and external references should reach the picker')
end)

h.run_test('ruff_organizes_live_notebook_in_one_undo', function()
  local nb = vim.json.decode(table.concat(vim.fn.readfile(h.fixture_path('lsp_test.ipynb')), '\n'))
  nb.cells[1].id = 'imports'
  nb.cells[1].source = 'import sys, os'
  nb.cells[2].id = 'consumer'
  nb.cells[2].source = 'import pathlib\nimport json\n\nprint(sys.version)'
  nb.cells[2].outputs = { { output_type = 'stream', name = 'stdout', text = { 'existing output\n' } } }
  table.insert(nb.cells, 2, { id = 'notes', cell_type = 'markdown', source = 'import z\nimport a', metadata = { keep = true } })
  local path = vim.fn.tempname() .. '.ipynb'
  vim.fn.writefile({ vim.json.encode(nb) }, path)
  local state = h.open_notebook_path(path)
  h.assert_true(vim.wait(5000, function()
    return #vim.lsp.get_clients({ bufnr = state.shadow_buf, name = 'ruff' }) > 0
  end))
  h.enter_cell(3)
  local buf = state.edit_state.buf
  local notify = vim.notify
  local stale = false
  vim.notify = function(msg, ...)
    if msg:lower():find('the notebook changed', 1, true) then stale = true else notify(msg, ...) end
  end
  local ok, err = pcall(function()
    vim.lsp.buf.code_action({ context = { only = { 'source.organizeImports' } }, apply = true })
    -- Type before the server responds. No part of its earlier edit should land.
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'import time' })
    h.assert_true(vim.wait(5000, function() return stale end))
    h.assert_eq(state.cells[1].source, nb.cells[1].source)
  end)
  vim.notify = notify
  if not ok then error(err) end
  local unsorted = 'import time\n' .. nb.cells[3].source
  local sorted = 'import json\nimport pathlib\nimport time\n\nprint(sys.version)'
  vim.lsp.buf.code_action({ context = { only = { 'source.organizeImports' } }, apply = true })
  h.assert_true(vim.wait(5000, function() return state.cells[3].source == sorted end), 'Ruff should sort the live notebook')
  h.assert_eq(state.cells[1].source, 'import os\nimport sys')
  h.assert_eq(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'), sorted)
  h.assert_eq(vim.api.nvim_get_current_buf(), buf)
  h.assert_eq(state.edit_state.start_line, require('ipynb.cells').get_content_range(state, 3))
  require('ipynb.edit').global_undo(state)
  h.assert_eq(state.cells[1].source, nb.cells[1].source)
  h.assert_eq(state.cells[3].source, unsorted, 'One undo should retain the preceding edit')
  h.exit_cell()
  -- Select the Ruff action from the ordinary source-actions menu.
  vim.lsp.buf.code_action({
    context = { only = { 'source' } },
    filter = function(action) return action.kind == 'source.organizeImports.ruff' end,
    apply = true,
  })
  h.assert_true(vim.wait(5000, function() return state.cells[3].source == sorted end))
  h.assert_eq(vim.api.nvim_get_current_buf(), state.facade_buf)
  h.assert_eq(#vim.fn.win_findbuf(state.shadow_buf), 0)
  h.assert_false(vim.bo[state.shadow_buf].modified)
  vim.cmd('write')
  local saved = vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
  h.assert_eq(#saved.cells, 3)
  for i, cell in ipairs(saved.cells) do
    h.assert_eq(cell.id, nb.cells[i].id)
    h.assert_true(vim.deep_equal(cell.metadata, nb.cells[i].metadata))
    h.assert_eq(table.concat(cell.source), state.cells[i].source)
  end
  h.assert_eq(state.cells[2].source, nb.cells[2].source)
  h.assert_true(vim.deep_equal(saved.cells[3].outputs, nb.cells[3].outputs))
end)

h.run_test('fix_all_is_disabled_for_notebooks', function()
  local notebook = vim.json.decode(table.concat(vim.fn.readfile(h.fixture_path('lsp_test.ipynb')), '\n'))
  notebook.cells[1].source = 'import sys\nimport os\nimport math'
  notebook.cells[2].source = 'print(os.name, sys.version)'
  local path = vim.fn.tempname() .. '.ipynb'
  vim.fn.writefile({ vim.json.encode(notebook) }, path)
  local state = h.open_notebook_path(path)
  local ruff
  h.assert_true(vim.wait(5000, function()
    ruff = vim.lsp.get_clients({ bufnr = state.shadow_buf, name = 'ruff' })[1]
    return ruff ~= nil
  end), 'Ruff should attach for source actions')

  local original_shadow = vim.api.nvim_buf_get_lines(state.shadow_buf, 0, -1, false)
  local params = vim.lsp.util.make_range_params(0, ruff.offset_encoding)
  local reason = 'Fix All is unsupported in notebooks'
  params.context = { only = { 'source.fixAll' }, diagnostics = {} }
  local reply = ruff:request_sync('textDocument/codeAction', params, 5000, state.facade_buf)
  h.assert_true(reply and vim.deep_equal(reply.result, {}), 'Fix All should be absent from the notebook menu')

  local notify = vim.notify
  local message
  vim.notify = function(msg) message = msg end
  local ok, err = pcall(function()
    local function invoke_actions()
      for _, requested in ipairs({ 'source.fixAll', 'source.fixAll.ruff', 'notebook.source.fixAll.ruff' }) do
        message = nil
        vim.lsp.buf.code_action({ context = { only = { requested }, diagnostics = {} }, apply = true })
        h.assert_eq(message, reason, requested)
      end
    end
    invoke_actions()
    h.enter_cell(1)
    invoke_actions()
    h.exit_cell()
  end)
  vim.notify = notify
  if not ok then error(err) end
  h.assert_eq(vim.api.nvim_get_current_buf(), state.facade_buf)
  h.assert_false(vim.bo[state.facade_buf].modified)
  h.assert_false(vim.bo[state.shadow_buf].modified)
  h.assert_eq(#vim.fn.win_findbuf(state.shadow_buf), 0)
  h.assert_true(vim.deep_equal(original_shadow, vim.api.nvim_buf_get_lines(state.shadow_buf, 0, -1, false)))
  vim.cmd('write')
  local saved = require('ipynb.io').read_ipynb(path)
  h.assert_eq(#saved, 2)
  for i, cell in ipairs(saved) do h.assert_eq(cell.source, notebook.cells[i].source) end
end)

h.run_test('code_action_defaults_merge_with_user_options', function()
  local config = require('ipynb.config')
  local original = config.get()
  local imports = 'source.organizeImports'
  local actions = { { title = 'Organize', kind = imports .. '.ruff' }, { title = 'Fix', kind = 'quickfix' } }
  local offered = require('ipynb.lsp.workspace').code_actions
  local ok, err = pcall(function()
    config.setup({ codeActions = { ruff = { quickfix = 'whole_notebook' }, other = { quickfix = 'each_cell' } } })
    h.assert_eq(config.get().codeActions.ruff[imports], 'each_cell')
    h.assert_eq(#offered('ruff', actions), 2)
    h.assert_eq(#offered('other', actions), 1)
    h.assert_eq(#offered('unlisted', actions), 0)
    h.assert_eq(#offered('ruff', { { kind = imports .. '.other' }, { kind = imports .. '.subkind.ruff' } }), 0)
    h.assert_eq(#offered('ruff', { { title = 'Organize', kind = imports } }), 1)

    config.setup({ codeActions = { ruff = { [imports] = 'whole_notebook' } } })
    h.assert_eq(config.get().codeActions.ruff[imports], 'whole_notebook')
    config.setup({ codeActions = { ruff = { [imports .. '.ruff'] = false } } })
    h.assert_eq(#offered('ruff', actions), 0)
    config.setup({})
    h.assert_eq(config.get().codeActions.ruff[imports], 'each_cell')
    h.assert_eq(#offered('ruff', actions), 1)
  end)
  config.setup(original)
  if not ok then error(err) end
end)

h.run_test('notebook_action_allowlist_checks_provider_kind_and_input_granularity', function()
  local workspace = require('ipynb.lsp.workspace')
  local actions = {
    { title = 'Organize', kind = 'source.organizeImports.ruff', data = 'resolve later' },
    { title = 'Remove import', kind = 'quickfix', edit = { changes = {} } },
    { title = 'Run command', command = 'server.command' },
    { title = 'Deferred refactor', kind = 'refactor', data = { resolve = true } },
  }
  h.assert_eq(#workspace.code_actions('another-server', actions), 0)
  local allowed = workspace.code_actions('ruff', actions)
  h.assert_eq(#allowed, 1)
  h.assert_eq(allowed[1].command, 'ipynb.codeAction')
  h.assert_eq(allowed[1].edit, nil)

  local nb = vim.json.decode(table.concat(vim.fn.readfile(h.fixture_path('lsp_test.ipynb')), '\n'))
  nb.cells[1].source = 'import sys\nprint("one")'
  nb.cells[2].source = 'import os\nprint(sys.version)'
  local path = vim.fn.tempname() .. '.ipynb'
  vim.fn.writefile({ vim.json.encode(nb) }, path)
  local state = h.open_notebook_path(path)
  local client
  h.assert_true(vim.wait(5000, function()
    client = vim.lsp.get_clients({ bufnr = state.shadow_buf, name = 'ruff' })[1]
    return client ~= nil
  end))
  local config = require('ipynb.config')
  local original = config.get()
  local kind = 'source.fixAll.ruff'
  local function configure(scope)
    config.setup(vim.tbl_deep_extend('force', original, { codeActions = { ruff = { [kind] = scope } } }))
  end
  local ok, err = pcall(function()
    configure('each_cell')
    h.enter_cell(2)
    vim.lsp.buf.code_action({ context = { only = { kind } }, apply = true })
    h.assert_true(vim.wait(5000, function() return state.cells[2].source == 'print(sys.version)' end))
    h.assert_eq(state.cells[1].source, 'print("one")', 'Cell 1 was analyzed independently of cell 2')
    require('ipynb.edit').global_undo(state)
    h.assert_eq(state.cells[1].source, nb.cells[1].source)
    h.assert_eq(state.cells[2].source, nb.cells[2].source)
    h.exit_cell()

    configure('whole_notebook')
    vim.lsp.buf.code_action({ context = { only = { kind } }, apply = true })
    h.assert_true(vim.wait(5000, function() return state.cells[2].source == 'print(sys.version)' end))
    h.assert_eq(state.cells[1].source, nb.cells[1].source, 'Whole-notebook analysis sees the later use of sys')
    h.assert_false(vim.bo[state.shadow_buf].modified)
    require('ipynb.edit').global_undo(state)

    config.setup(vim.tbl_deep_extend('force', original, { codeActions = { ruff = { quickfix = 'whole_notebook' } } }))
    local row = require('ipynb.cells').get_content_range(state, 2)
    vim.api.nvim_win_set_cursor(0, { row + 1, 7 })
    vim.lsp.buf.code_action({
      context = { only = { 'quickfix' } }, apply = true,
      filter = function(action) return action.title:lower():find('remove unused import', 1, true) ~= nil end,
    })
    h.assert_true(vim.wait(5000, function() return state.cells[2].source == 'print(sys.version)' end),
      'User-configured quickfix should execute the selected fix')
    h.assert_eq(state.cells[1].source, nb.cells[1].source, 'A different quickfix title should be left alone')
  end)
  config.setup(original)
  if not ok then error(err) end
end)

h.run_test('code_actions_stage_sequential_edits_and_cell_eof', function()
  local stage = require('ipynb.lsp.action_edits').stage
  local state = h.open_notebook('lsp_test.ipynb')
  local scratch = vim.api.nvim_create_buf(false, true)
  local client = { offset_encoding = 'utf-16' }
  local uri = vim.uri_from_fname(state.shadow_path)
  local function change(row, start_col, end_col, text)
    return { textDocument = { uri = uri, version = vim.NIL }, edits = { {
      range = { start = { line = row, character = start_col }, ['end'] = { line = row, character = end_col } },
      newText = text,
    } } }
  end
  local doc = { uri = uri, cell = 1, synthetic_eol = true }
  local updates = {}
  stage(state, doc, { documentChanges = {
    change(0, 0, 0, 'XX'), change(0, 2, 3, 'D'), change(2, 0, 0, '# appended\n'),
  } }, client, scratch, updates)
  h.assert_eq(table.concat(updates[1], '\n'), "XXDef hello():\n    return 'Hello'\n# appended")

  local cells = require('ipynb.cells')
  local first = cells.get_content_range(state, 1)
  local second = cells.get_content_range(state, 2)
  local changes = { change(first, 0, 0, '# added\n'), change(second + 1, 0, 6, 'answer') }
  updates = {}
  stage(state, { uri = uri }, { documentChanges = changes }, client, scratch, updates)
  h.assert_eq(updates[2][1], 'answer = hello()', 'Earlier insertion should shift the second edit')
  changes[3] = { kind = 'delete', uri = uri }
  updates = {}
  h.assert_false(pcall(stage, state, { uri = uri }, { documentChanges = changes }, client, scratch, updates))
  h.assert_true(next(updates) == nil, 'Rejected action must discard earlier batches')
  vim.api.nvim_buf_delete(scratch, { force = true })
end)

h.run_test('each_cell_quickfix_waits_for_pushed_diagnostics', function()
  local state = h.open_notebook('lsp_test.ipynb')
  local first, second = state.cells[1].source, state.cells[2].source
  local diag = { message = 'Example', range = {
    start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 3 },
  } }
  local opened, closed, requests = {}, {}, {}
  local client = { id = 99991, name = 'test_push', offset_encoding = 'utf-16' }
  function client:supports_method() return false end
  function client:notify(method, params)
    local uri = params.textDocument.uri
    if method == 'textDocument/didOpen' then
      table.insert(opened, uri)
      local report = #opened == 1 and {} or { diag }
      vim.defer_fn(function()
        vim.lsp.diagnostic.on_publish_diagnostics(nil, { uri = uri, diagnostics = report }, { client_id = self.id })
      end, 20)
    else
      table.insert(closed, uri)
    end
    return true
  end
  function client:request(_, params, callback)
    local diagnostics = params.context.diagnostics
    requests[#requests + 1] = diagnostics
    local actions = {}
    if #diagnostics > 0 then
      actions[1] = { title = 'Fix', kind = 'quickfix', edit = { changes = {
        [params.textDocument.uri] = { { range = diag.range, newText = 'new' } },
      } } }
    end
    vim.schedule(function() callback(nil, actions) end)
    return true
  end
  require('ipynb.lsp.document_actions').run(state, client, 'quickfix', 'each_cell')
  h.assert_true(vim.wait(3000, function() return #closed == 2 end), 'Both diagnostic reports should complete')
  h.assert_true(vim.deep_equal(opened, closed))
  h.assert_eq(#requests[1], 0)
  h.assert_true(vim.deep_equal(requests[2], { diag }))
  h.assert_eq(state.cells[1].source, first)
  h.assert_eq(state.cells[2].source, 'new' .. second:sub(4))
  for _, uri in ipairs(closed) do h.assert_eq(vim.fn.bufexists(vim.uri_to_fname(uri)), 0) end
end)

h.run_test('workspace_edits_reject_shadow_before_editing_other_files', function()
  local state = h.open_notebook('lsp_test.ipynb')
  local external = vim.fn.tempname() .. '.py'
  vim.fn.writefile({ 'original' }, external)
  local uri = vim.uri_from_fname(external)
  local shadow_uri = vim.uri_from_fname(state.shadow_path)
  local edits = { { range = { start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 8 } },
    newText = 'changed' } }
  local external_edit = { textDocument = { uri = uri, version = vim.NIL }, edits = edits }
  for _, workspace_edit in ipairs({
    { changes = { [shadow_uri] = edits, [uri] = edits } },
    { documentChanges = { external_edit, { textDocument = { uri = shadow_uri }, edits = edits } } },
    { documentChanges = { external_edit, { kind = 'delete', uri = shadow_uri } } },
  }) do
    local ok, err = pcall(vim.lsp.util.apply_workspace_edit, workspace_edit, 'utf-16')
    h.assert_false(ok)
    h.assert_true(tostring(err):find('cannot safely edit notebook cells', 1, true))
  end
  local buf = vim.uri_to_bufnr(uri)
  vim.fn.bufload(buf)
  h.assert_eq(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], 'original')
  h.assert_false(vim.bo[state.shadow_buf].modified)
  vim.lsp.util.apply_workspace_edit({ documentChanges = { external_edit } }, 'utf-16')
  h.assert_eq(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], 'changed')
  vim.api.nvim_buf_delete(buf, { force = true })
end)

h.run_test('cell_completion_replaces_pending_dict_key', function()
  local notebook = vim.json.decode(table.concat(vim.fn.readfile(h.fixture_path('lsp_test.ipynb')), '\n'))
  notebook.cells[1].source = 'from typing import TypedDict'
  notebook.cells[2].source = table.concat({
    'class Options(TypedDict):', '    max_concurrency: int',
    'def f(config: Options): ...', 'f(config={})', 'print(1)',
  }, '\n')
  local path = vim.fn.tempname() .. '.ipynb'
  vim.fn.writefile({ vim.json.encode(notebook) }, path)
  local state = h.open_notebook_path(path)
  h.assert_true(wait_for_lsp(), 'Python LSP should attach')
  h.enter_cell(2)
  local buf = h.get_edit_buf()
  local client
  for _, candidate in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    if candidate.name:match('pyright') then client = candidate end
  end
  h.assert_true(client ~= nil, 'Expected Pyright or Basedpyright')

  -- Add a line and a partial quoted key before TextChangedI. A shadow-only
  -- update using the old cell length would shift the following line twice.
  vim.api.nvim_buf_set_lines(buf, 3, 4, false, { '# options', 'f(config={"ma"})' })
  local params = {
    textDocument = { uri = vim.uri_from_bufnr(buf) }, position = { line = 4, character = 13 },
    context = { triggerKind = 1 },
  }
  local result
  client:request('textDocument/completion', params, function(_, reply) result = reply end, buf)
  h.assert_true(vim.wait(10000, function() return result ~= nil end), 'Expected a completion reply')
  local key_edit
  for _, item in ipairs(result.items or result) do
    if item.label:find('max_concurrency', 1, true) then key_edit = item.textEdit end
  end
  h.assert_true(key_edit ~= nil, 'Server should see the pending key and offer max_concurrency')
  h.assert_eq(key_edit.range.start.line, 4, 'Completion should target the cell-relative line')
  -- Neovim's aggregate API should pass through the same translation once.
  local replies = vim.lsp.buf_request_sync(buf, 'textDocument/completion', params, 10000)
  local reply = replies and replies[client.id] and replies[client.id].result
  h.assert_true(reply ~= nil, 'Expected an aggregate completion reply')
  local same_edit = false
  for _, item in ipairs(reply.items or reply) do
    if item.label:find('max_concurrency', 1, true) then
      same_edit = vim.deep_equal(item.textEdit, key_edit)
    end
  end
  h.assert_true(same_edit, 'Direct and aggregate requests should agree on the edit range')
  vim.lsp.util.apply_text_edits({ key_edit }, buf, client.offset_encoding)
  vim.api.nvim_exec_autocmds('TextChangedI', { buffer = buf })
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  h.assert_eq(lines[5], 'f(config={"max_concurrency"})', 'Replace the quoted prefix exactly once')
  h.assert_eq(lines[6], 'print(1)', 'Preserve the following line')
  local start = state.edit_state.start_line
  h.assert_eq(table.concat(vim.api.nvim_buf_get_lines(state.shadow_buf, start, start + #lines, false), '\n'),
    table.concat(lines, '\n'), 'Shadow should match after normal edit synchronization')
  h.exit_cell()
end)

h.run_test('cell_completion_range_shapes_and_resolve', function()
  local state = h.open_notebook('lsp_test.ipynb')
  h.enter_cell(2)
  local edit = state.edit_state
  local first = edit.start_line
  local function range(line)
    return { start = { line = line, character = 1 }, ['end'] = { line = line, character = 2 } }
  end
  local function round_trip(method, params, reply)
    local sent, received, failure
    require('ipynb.lsp.completion').request_from_cell({}, function(_, _, outgoing, respond, buf)
      h.assert_eq(buf, state.shadow_buf, 'Server should receive the shadow document')
      sent = outgoing
      respond(nil, vim.deepcopy(reply), { bufnr = buf })
    end, state, method, params, function(err, result, ctx)
      h.assert_eq(ctx.bufnr, edit.buf, 'Reply belongs to the edit buffer')
      received, failure = result, err
    end)
    return received, sent, failure
  end
  local item = {
    label = 'key', textEdit = { insert = range(first), replace = range(first), newText = 'key' },
    additionalTextEdits = { { range = range(first + 1), newText = 'tail' } },
    data = { range = range(first) },
  }
  local external = { label = 'auto-import', additionalTextEdits = { { range = range(0), newText = 'import x' } } }
  local method = 'textDocument/completion'
  local list = round_trip(method, {}, {
    items = { item, external }, itemDefaults = { editRange = range(first) }, isIncomplete = true,
  })
  h.assert_eq(#list.items, 1, 'An edit targeting another cell must not be applied in this one')
  h.assert_eq(list.itemDefaults.editRange.start.line, 0, 'Translate default text edit')
  local local_item = list.items[1]
  h.assert_eq(local_item.textEdit.insert.start.line, 0)
  h.assert_eq(local_item.textEdit.replace['end'].line, 0)
  h.assert_eq(local_item.additionalTextEdits[1].range.start.line, 1)
  local resolved, sent = round_trip('completionItem/resolve', local_item, item)
  h.assert_true(vim.deep_equal(sent, item), 'Resolve should restore server coordinates and preserve opaque data')
  h.assert_true(vim.deep_equal(resolved, local_item), 'Resolved item should return in cell coordinates')
  local defaults = round_trip(method, {}, {
    items = { { label = 'key' } }, itemDefaults = { editRange = { insert = range(first), replace = range(first) } },
  })
  h.assert_eq(defaults.itemDefaults.editRange.insert.start.line, 0)
  h.assert_eq(defaults.itemDefaults.editRange.replace['end'].line, 0)
  h.exit_cell()
end)

--------------------------------------------------------------------------------
-- Test: Hover (K) from facade buffer
-- Position cursor on identifier, request hover info.
-- Expected: Get hover content with type information.
--------------------------------------------------------------------------------
h.run_test('hover_from_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Position cursor on "hello" in cell 1
  local content_start, _ = cells_mod.get_content_range(state, 1)
  h.assert_hover_preview(content_start + 1, 4, 'hello')
end)

--------------------------------------------------------------------------------
-- Test: Hover (K) from edit buffer
-- Enter cell, position cursor, request hover.
--------------------------------------------------------------------------------
h.run_test('hover_from_edit', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  h.enter_cell(2)
  h.assert_hover_preview(1, 9, 'hello')
  h.exit_cell()
end)

-- Neovim 0.12+ discards hover replies after the cursor leaves the symbol.
if vim.fn.has('nvim-0.12') == 1 then
  h.run_test('hover_from_edit_discards_stale_reply', function()
    local state = h.open_notebook('lsp_test.ipynb')
    h.assert_true(wait_for_lsp(), 'LSP should attach')
    h.enter_cell(2)
    local edit_buf = h.get_edit_buf()
    local clients = vim.lsp.get_clients({ bufnr = state.shadow_buf, method = 'textDocument/hover' })
    local function hover_pending()
      for _, client in ipairs(clients) do
        for _, request in pairs(client.requests) do
          if request.method == 'textDocument/hover' then
            return true
          end
        end
      end
      return false
    end

    vim.api.nvim_win_set_cursor(0, { 1, 9 })
    vim.lsp.buf.hover()
    h.assert_true(hover_pending(), 'Expected an outstanding hover request')
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    h.assert_true(vim.wait(10000, function() return not hover_pending() end), 'Hover should finish')
    h.assert_true(vim.b[edit_buf].lsp_floating_preview == nil, 'Stale hover should stay closed')
    h.exit_cell()
  end)
end

--------------------------------------------------------------------------------
-- Test: Document highlight handler uses facade buffer
--------------------------------------------------------------------------------
h.run_test('document_highlight_facade_handler', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  if not lsp_supports_method(state, 'textDocument/documentHighlight') then
    print('  SKIP: documentHighlight not supported by LSP')
    return
  end

  -- Position cursor on "hello"
  local cells_mod = require('ipynb.cells')
  local content_start, _ = cells_mod.get_content_range(state, 1)
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 4 })

  local orig_handler = vim.lsp.handlers['textDocument/documentHighlight']
  if not orig_handler then
    print('  SKIP: documentHighlight handler not available')
    return
  end

  local seen_bufnr = nil
  vim.lsp.handlers['textDocument/documentHighlight'] = function(err, result, ctx, config)
    if ctx and ctx.bufnr then
      seen_bufnr = ctx.bufnr
    end
    return orig_handler(err, result, ctx, config)
  end

  local params = vim.lsp.util.make_position_params()
  vim.lsp.buf_request(state.facade_buf, 'textDocument/documentHighlight', params, nil)

  vim.wait(5000, function() return seen_bufnr ~= nil end, 100)

  -- Restore handler
  vim.lsp.handlers['textDocument/documentHighlight'] = orig_handler

  h.assert_eq(seen_bufnr, state.facade_buf, 'DocumentHighlight should target facade buffer')
end)

--------------------------------------------------------------------------------
-- Test: Inlay hint handler uses facade buffer
--------------------------------------------------------------------------------
h.run_test('inlay_hint_facade_handler', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  if not lsp_supports_method(state, 'textDocument/inlayHint') then
    print('  SKIP: inlayHint not supported by LSP')
    return
  end

  local orig_handler = vim.lsp.handlers['textDocument/inlayHint']
  if not orig_handler then
    print('  SKIP: inlayHint handler not available')
    return
  end

  local seen_bufnr = nil
  vim.lsp.handlers['textDocument/inlayHint'] = function(err, result, ctx, config)
    if ctx and ctx.bufnr then
      seen_bufnr = ctx.bufnr
    end
    return orig_handler(err, result, ctx, config)
  end

  -- Request inlay hints for full buffer range
  local line_count = vim.api.nvim_buf_line_count(state.facade_buf)
  local params = {
    textDocument = { uri = vim.uri_from_fname(state.facade_path) },
    range = {
      start = { line = 0, character = 0 },
      ['end'] = { line = math.max(line_count - 1, 0), character = 0 },
    },
  }

  vim.lsp.buf_request(state.facade_buf, 'textDocument/inlayHint', params, nil)
  vim.wait(5000, function() return seen_bufnr ~= nil end, 100)

  -- Restore handler
  vim.lsp.handlers['textDocument/inlayHint'] = orig_handler

  h.assert_eq(seen_bufnr, state.facade_buf, 'Inlay hints should target facade buffer')
end)

--------------------------------------------------------------------------------
-- Test: Selection range handler uses facade buffer
--------------------------------------------------------------------------------
h.run_test('selection_range_facade_handler', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  if not lsp_supports_method(state, 'textDocument/selectionRange') then
    print('  SKIP: selectionRange not supported by LSP')
    return
  end

  -- Position cursor on "hello"
  local cells_mod = require('ipynb.cells')
  local content_start, _ = cells_mod.get_content_range(state, 1)
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 4 })

  local orig_handler = vim.lsp.handlers['textDocument/selectionRange']
  if not orig_handler then
    print('  SKIP: selectionRange handler not available')
    return
  end

  local seen_bufnr = nil
  local got_result = false
  vim.lsp.handlers['textDocument/selectionRange'] = function(err, result, ctx, config)
    if ctx and ctx.bufnr then
      seen_bufnr = ctx.bufnr
    end
    got_result = true
    return orig_handler(err, result, ctx, config)
  end

  local params = vim.lsp.util.make_position_params()
  params.positions = { params.position }
  params.position = nil
  vim.lsp.buf_request(state.facade_buf, 'textDocument/selectionRange', params, nil)

  vim.wait(5000, function() return got_result end, 100)

  -- Restore handler
  vim.lsp.handlers['textDocument/selectionRange'] = orig_handler

  h.assert_true(got_result, 'Should get selectionRange response')
  h.assert_eq(seen_bufnr, state.facade_buf, 'Selection range should target facade buffer')
end)

--------------------------------------------------------------------------------
-- Test: vim.lsp.buf.definition() uses client:request() - must be wrapped
-- This tests the client.request wrapping (not buf_request).
-- vim.lsp.buf.definition/declaration/implementation use client:request directly.
--------------------------------------------------------------------------------
h.run_test('vim_lsp_buf_definition_from_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Position cursor on "hello" in cell 2 (usage)
  local content_start, _ = cells_mod.get_content_range(state, 2)
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 9 })  -- "result = hello" -> col 9 is 'h'

  -- Track if we jumped to a valid location
  local initial_line = vim.api.nvim_win_get_cursor(0)[1]
  local jumped = false

  -- Call vim.lsp.buf.definition() (uses client:request internally)
  -- This should trigger our wrapped client.request
  vim.lsp.buf.definition()

  -- Wait for jump (vim.lsp.buf.definition jumps synchronously or async)
  vim.wait(5000, function()
    local new_line = vim.api.nvim_win_get_cursor(0)[1]
    if new_line ~= initial_line then
      jumped = true
      return true
    end
    return false
  end, 100)

  -- If we jumped, verify we ended up in the facade buffer (not shadow)
  local current_buf = vim.api.nvim_get_current_buf()
  h.assert_true(current_buf ~= state.shadow_buf,
    'Should not jump to shadow buffer - should stay in facade')

  -- Should be in the facade buffer
  h.assert_eq(current_buf, state.facade_buf,
    string.format('Should be in facade buffer, got buf %d (facade=%d, shadow=%d)',
      current_buf, state.facade_buf, state.shadow_buf))
end)

--------------------------------------------------------------------------------
-- Test: vim.lsp.buf.declaration() uses client:request() - must be wrapped
-- Tests the same wrapping for declaration.
--------------------------------------------------------------------------------
h.run_test('vim_lsp_buf_declaration_from_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Position cursor on "hello" in cell 2 (usage)
  local content_start, _ = cells_mod.get_content_range(state, 2)
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 9 })

  -- Call vim.lsp.buf.declaration() (uses client:request internally)
  -- Note: pyright may not distinguish declaration from definition for Python
  vim.lsp.buf.declaration()

  -- Wait a bit
  vim.wait(2000, function() return false end, 100)

  -- Verify we didn't end up in the shadow buffer
  local current_buf = vim.api.nvim_get_current_buf()
  h.assert_true(current_buf ~= state.shadow_buf,
    'Should not jump to shadow buffer after declaration')
end)

--------------------------------------------------------------------------------
-- Test: vim.lsp.buf.type_definition() uses client:request() - must be wrapped
--------------------------------------------------------------------------------
h.run_test('vim_lsp_buf_type_definition_from_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Position cursor on "hello" in cell 2
  local content_start, _ = cells_mod.get_content_range(state, 2)
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 9 })

  -- Call vim.lsp.buf.type_definition()
  vim.lsp.buf.type_definition()

  vim.wait(2000, function() return false end, 100)

  local current_buf = vim.api.nvim_get_current_buf()
  h.assert_true(current_buf ~= state.shadow_buf,
    'Should not jump to shadow buffer after type_definition')
end)

--------------------------------------------------------------------------------
-- Test: vim.lsp.buf.implementation() uses client:request() - must be wrapped
--------------------------------------------------------------------------------
h.run_test('vim_lsp_buf_implementation_from_facade', function()
  h.open_notebook('lsp_test.ipynb')
  h.assert_true(wait_for_lsp(), 'LSP should attach')

  local state = h.get_state()
  local cells_mod = require('ipynb.cells')

  -- Position cursor on "hello" in cell 1 (definition)
  local content_start, _ = cells_mod.get_content_range(state, 1)
  vim.api.nvim_win_set_cursor(0, { content_start + 1, 4 })

  -- Call vim.lsp.buf.implementation()
  vim.lsp.buf.implementation()

  vim.wait(2000, function() return false end, 100)

  local current_buf = vim.api.nvim_get_current_buf()
  h.assert_true(current_buf ~= state.shadow_buf,
    'Should not jump to shadow buffer after implementation')
end)

--------------------------------------------------------------------------------
-- Test: Shadow buffer content is correct
-- Code cells have content, markdown cells are blank.
--------------------------------------------------------------------------------
h.run_test('shadow_buffer_content', function()
  h.open_notebook('mixed.ipynb')

  local state = h.get_state()
  local shadow_lines = vim.api.nvim_buf_get_lines(state.shadow_buf, 0, -1, false)
  local cells_mod = require('ipynb.cells')

  for i, cell in ipairs(state.cells) do
    local content_start, content_end = cells_mod.get_content_range(state, i)

    if cell.type == 'code' then
      -- Code cells should have non-blank content in shadow
      local has_content = false
      for line = content_start, content_end do
        if shadow_lines[line + 1] and shadow_lines[line + 1] ~= '' then
          has_content = true
          break
        end
      end
      h.assert_true(has_content,
        string.format('Code cell %d should have content in shadow', i))
    else
      -- Markdown cells should be blank in shadow
      for line = content_start, content_end do
        h.assert_eq(shadow_lines[line + 1], '',
          string.format('Markdown cell %d line %d should be blank in shadow', i, line))
      end
    end
  end
end)

--------------------------------------------------------------------------------
-- Test: Format cell from edit float
-- Enter edit mode, trigger format, verify no errors and content is formatted.
--------------------------------------------------------------------------------
h.run_test('format_cell_from_edit_float', function()
  -- Create a notebook with poorly formatted code
  local tests_dir = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
  local format_notebook = tests_dir .. '/fixtures/format_test.ipynb'

  local format_content = vim.json.encode({
    cells = {
      {
        cell_type = 'code',
        execution_count = vim.NIL,
        metadata = {},
        outputs = {},
        source = { 'x=1+2' },  -- No spaces around operators
      },
    },
    metadata = {
      kernelspec = { display_name = 'Python 3', language = 'python', name = 'python3' },
      language_info = { name = 'python', version = '3.11.0' },
    },
    nbformat = 4,
    nbformat_minor = 5,
  })
  vim.fn.writefile({ format_content }, format_notebook)

  vim.cmd('edit ' .. format_notebook)
  vim.wait(100)

  h.assert_true(wait_for_lsp(), 'LSP should attach')

  -- Enter edit mode for cell 1
  h.enter_cell(1)
  local state = h.get_state()
  local edit_buf = h.get_edit_buf()

  h.assert_true(edit_buf ~= nil, 'Should be in edit mode')
  h.assert_true(state.edit_state ~= nil, 'Edit state should exist')

  -- Get content before format
  local before = vim.api.nvim_buf_get_lines(edit_buf, 0, -1, false)
  h.assert_eq(before[1], 'x=1+2', 'Content before format should be unformatted')

  -- Trigger format via format_cell (this is what the bug was about)
  local format_mod = require('ipynb.lsp.format')
  local format_done = false
  local format_error = nil

  -- Wrap in pcall to catch the error that was occurring
  local ok, err = pcall(function()
    format_mod.format_cell(state, 1, function()
      format_done = true
    end)
  end)

  if not ok then
    format_error = err
  end

  -- Wait for format to complete
  vim.wait(5000, function() return format_done or format_error end, 100)

  -- Clean up
  h.exit_cell()
  vim.fn.delete(format_notebook)

  -- Assert no error occurred during formatting
  h.assert_true(format_error == nil,
    'Format should not error: ' .. tostring(format_error))
end)

--------------------------------------------------------------------------------
-- Print summary and exit
--------------------------------------------------------------------------------
local success = h.summary()
if success then
  vim.cmd('qa!')
else
  vim.cmd('cquit 1')
end
