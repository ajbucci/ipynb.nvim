local h = require('tests.helpers')
local api = vim.api
local function notebook()
  local path = vim.fn.tempname() .. '.ipynb'
  vim.fn.writefile(vim.fn.readfile(h.fixture_path('three_cells.ipynb')), path)
  return h.open_notebook_path(path), path
end

h.run_test('ordinary write protects external notebook edits', function()
  local _, path = notebook()
  local changed = vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
  changed.cells[1].source = { 'external edit' }
  vim.fn.writefile({ vim.json.encode(changed) }, path)
  assert(not pcall(vim.cmd.write), 'ordinary write replaced external edits')
  assert(table.concat(vim.fn.readfile(path)):find('external edit', 1, true))
  vim.cmd('write!')
  assert(not table.concat(vim.fn.readfile(path)):find('external edit', 1, true))
  vim.cmd.write()
end)

if h.summary() then vim.cmd('qa!') else vim.cmd('cquit 1') end
