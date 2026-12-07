-- Focused tests for cell output stream handling

local h = require('tests.helpers')
local output = require('ipynb.output')

print('=' .. string.rep('=', 59))
print('Running output stream tests')
print('=' .. string.rep('=', 59))

local function stream(name, text)
  return {
    output_type = 'stream',
    name = name,
    text = text,
  }
end

h.run_test('tqdm_updates_replace_the_current_line', function()
  local cell = { outputs = {} }
  local updates = {
    '\r  0%|          | 0/5 [00:00<?, ?it/s]',
    '\r 20%|██        | 1/5 [00:01<00:04, 1.00s/it]',
    '\r 40%|████      | 2/5 [00:02<00:03, 1.00s/it]',
    '\r 60%|██████    | 3/5 [00:03<00:02, 1.00s/it]',
    '\r 80%|████████  | 4/5 [00:04<00:01, 1.00s/it]',
    '\r100%|██████████| 5/5 [00:05<00:00, 1.00s/it]',
    '\r100%|██████████| 5/5 [00:05<00:00, 1.00s/it]',
    '\n',
  }

  for _, text in ipairs(updates) do
    output.append_output(cell, stream('stderr', text))
  end

  h.assert_eq(#cell.outputs, 1, 'Adjacent tqdm updates should be coalesced')
  h.assert_eq(
    cell.outputs[1].text,
    '100%|██████████| 5/5 [00:05<00:00, 1.00s/it]\n',
    'Only the final progress bar state should remain'
  )
  h.assert_true(not cell.outputs[1].text:find('\r', 1, true), 'Carriage returns should not remain')
end)

h.run_test('stream_updates_remain_visible_while_running', function()
  local cell = { outputs = {} }

  output.append_output(cell, stream('stderr', '\r  0%|          | 0/5'))
  h.assert_eq(cell.outputs[1].text, '  0%|          | 0/5')

  output.append_output(cell, stream('stderr', '\r 20%|██        | 1/5'))
  h.assert_eq(#cell.outputs, 1)
  h.assert_eq(cell.outputs[1].text, ' 20%|██        | 1/5')
end)

h.run_test('ordinary_stream_lines_are_preserved', function()
  local cell = { outputs = {} }

  output.append_output(cell, stream('stdout', 'before\n'))
  output.append_output(cell, stream('stdout', '\r0%'))
  output.append_output(cell, stream('stdout', '\r100%'))
  output.append_output(cell, stream('stdout', '\nafter\n'))

  h.assert_eq(#cell.outputs, 1)
  h.assert_eq(cell.outputs[1].text, 'before\n100%\nafter\n')
end)

h.run_test('carriage_return_cursor_is_preserved_across_chunks', function()
  local cell = { outputs = {} }

  output.append_output(cell, stream('stdout', 'abcdef'))
  output.append_output(cell, stream('stdout', '\r12'))
  output.append_output(cell, stream('stdout', '34'))

  h.assert_eq(cell.outputs[1].text, '1234ef')
end)

h.run_test('different_streams_and_rich_outputs_are_not_coalesced', function()
  local cell = { outputs = {} }

  output.append_output(cell, stream('stdout', 'out'))
  output.append_output(cell, stream('stderr', 'err'))
  output.append_output(cell, {
    output_type = 'execute_result',
    data = { ['text/plain'] = '42' },
  })
  output.append_output(cell, stream('stderr', 'later'))

  h.assert_eq(#cell.outputs, 4, 'Only adjacent streams with the same name should coalesce')
  h.assert_eq(cell.outputs[1].text, 'out')
  h.assert_eq(cell.outputs[2].text, 'err')
  h.assert_eq(cell.outputs[4].text, 'later')
end)

h.run_test('clear_outputs_resets_stream_cursor_state', function()
  local cell = { id = 'output-test', outputs = {} }
  local state = { cells = { cell } }

  output.append_output(cell, stream('stderr', '\r50%'))
  h.assert_true(cell._stream_state ~= nil)

  output.clear_outputs(state, 1)

  h.assert_eq(#cell.outputs, 0)
  h.assert_eq(cell._stream_state, nil)
end)

local function with_image_backend(callback, fail_first)
  local images = require('ipynb.images')
  local state = { facade_buf = vim.api.nvim_get_current_buf() }
  local cell = { id = 'image-cache' }
  local output = { output_type = 'display_data', data = { ['image/svg+xml'] = '<svg/>' } }
  local loaded, paths = {}, {}
  local old_snacks, supports = package.loaded.snacks, images.supports_placeholders
  images.supports_placeholders = function() return true end
  package.loaded.snacks = { image = {
    terminal = { size = function() return {} end, request = function() end },
    image = { new = function(path)
      if not loaded[path] then
        table.insert(paths, path)
        local failed = fail_first and #paths == 1
        loaded[path] = {
          id = #paths, info = { size = { width = 8, height = 16 } },
          failed = function() return failed end, ready = function() return not failed end,
        }
      end
      return loaded[path]
    end },
  } }
  local ok, err = xpcall(function()
    callback(function() return images.get_image_virt_lines(state, cell, output, 1) end,
      function() images.clear_images(state, cell.id) end, paths)
  end, debug.traceback)
  package.loaded.snacks, images.supports_placeholders = old_snacks, supports
  assert(ok, err)
end

h.run_test('image transfer source survives a placement redraw', function()
  with_image_backend(function(render, clear, paths)
    assert(render())
    local path = paths[1]
    clear()
    assert(vim.fn.filereadable(path) == 1, 'Kitty may still be reading this path')
    assert(vim.uv.fs_utime(path, 100, 100))
    assert(render())
    assert(vim.uv.fs_stat(path).mtime.sec == 100, 'redraw rewrote image in place')
    clear()
  end)
end)

h.run_test('recover from a cached failed image conversion', function()
  with_image_backend(function(render, clear, paths)
    assert(render(), 'a path cached as failed needs a fresh image object')
    clear()
    assert(render())
    assert(#paths == 2, 'redraw should reuse the recovered path')
    clear()
  end, true)
end)

---A notebook cell whose rendered output is a text row and 60 image rows, far
---taller than the window
local function cell_with_tall_output()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '# %%', 'plot()' })
  local rows = { { { '┄┄┄┄', 'IpynbBorder' } }, { { 'Figure 1', 'IpynbOutput' } } }
  for r = 1, 60 do
    table.insert(rows, { { ('image row %02d'):format(r), 'IpynbImage101' } })
  end
  local cell = {
    id = 'tall-output',
    outputs = { { output_type = 'display_data', data = { ['text/plain'] = 'Figure 1' } } },
  }
  local ns = vim.api.nvim_create_namespace('notebook_outputs')
  cell.output_extmark = vim.api.nvim_buf_set_extmark(buf, ns, 1, 0, { virt_lines = rows })
  return { facade_buf = buf, cells = { cell } }
end

h.run_test('output_float_shows_rendered_rows_as_lines', function()
  local state = cell_with_tall_output()
  output.open_output_float(state, 1)
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

  h.assert_eq(#lines, 61, 'One line per output row, without the separator')
  h.assert_eq(lines[1], 'Figure 1')
  h.assert_eq(lines[61], 'image row 60')
  local marks = vim.api.nvim_buf_get_extmarks(buf, -1, { 2, 0 }, { 2, -1 }, { details = true })
  h.assert_eq(marks[1] and marks[1][4].hl_group, 'IpynbImage101', 'Image rows keep their placeholder highlight')
  h.assert_eq(vim.wo.wrap, false, 'Image rows must not wrap')
  vim.cmd('close')
end)

h.run_test('output_float_scrolls_through_every_row', function()
  local state = cell_with_tall_output()
  output.open_output_float(state, 1)
  local win = vim.api.nvim_get_current_win()
  h.assert_true(vim.api.nvim_win_get_height(win) < 61, 'The output must be taller than the float')

  for n = 1, 40 do
    vim.cmd('exe "normal! \\<C-e>"')
    h.assert_eq(vim.fn.winsaveview().topline, n + 1, 'Each <C-e> scrolls one output row')
  end
  vim.cmd('normal! gg')
  local scroll = vim.wo.scroll
  vim.cmd('exe "normal! \\<C-d>"')
  h.assert_eq(vim.fn.winsaveview().topline, scroll + 1, '<C-d> scrolls half a window, not past the images')
  vim.cmd('close')
end)

local success = h.summary()
if success then
  vim.cmd('qa!')
else
  vim.cmd('cquit 1')
end
