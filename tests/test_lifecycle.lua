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

h.run_test('reload renders saved output only once', function()
  local state = notebook()
  state.cells[1].outputs = { { output_type = 'stream', name = 'stdout', text = 'hello' } }
  require('ipynb.output').render_all(state)
  vim.cmd.write()
  vim.cmd('edit!')
  local ns = api.nvim_get_namespaces().notebook_outputs
  h.assert_eq(#api.nvim_buf_get_extmarks(state.facade_buf, ns, 0, -1, {}), 1)
end)

h.run_test('shadow requests use the resolved buffer path', function()
  local dir = vim.fn.tempname()
  local link = dir .. '-link'
  vim.fn.mkdir(dir)
  assert(vim.uv.fs_symlink(dir, link, { dir = true }))
  local shadow = require('ipynb.config').get().shadow
  local location = shadow.location
  shadow.location = 'temp'
  local original = vim.fn.tempname
  vim.fn.tempname = function() return link .. '/notebook' end
  local ok, state = pcall(h.open_notebook, 'three_cells.ipynb')
  vim.fn.tempname = original
  shadow.location = location
  assert(ok, state)
  h.assert_eq(state.shadow_path, api.nvim_buf_get_name(state.shadow_buf))
end)

h.run_test('which-key descriptions belong to the notebook buffer', function()
  local saved, specs = package.loaded['which-key'], {}
  package.loaded['which-key'] = { add = function(spec) table.insert(specs, spec) end }
  local ok, state = pcall(notebook)
  package.loaded['which-key'] = saved
  assert(ok, state)
  assert(#specs > 0)
  for _, spec in ipairs(specs) do h.assert_eq(spec.buffer, state.facade_buf) end
end)

h.run_test('late bridge exit leaves the replacement kernel attached', function()
  local state = notebook()
  local start = vim.fn.jobstart
  local opts
  vim.fn.jobstart = function(_, callbacks) opts = callbacks return 123 end
  local ok, started = pcall(require('ipynb.kernel').start_bridge, state, vim.v.progpath)
  vim.fn.jobstart = start
  assert(ok and started)
  state.kernel.job_id = 124
  state.kernel.connected = true
  opts.on_stdout(123, { '{"type":"shutdown"}', '' })
  opts.on_exit(123, 0)
  local intact = state.kernel.job_id == 124 and state.kernel.connected
  state.kernel.job_id = nil
  assert(intact, 'old bridge detached the replacement')
end)

h.run_test('shutdown clears active indicators and live clocks', function()
  local state = notebook()
  state.kernel = { pending_cells = { [state.cells[2].id] = { started_ns = 1 } }, connected = true }
  state.cells[1].execution_state = 'queued'
  state.cells[2].execution_state = 'busy'
  require('ipynb.kernel').shutdown(state)
  assert(state.cells[1].execution_state == 'idle' and state.cells[2].execution_state == 'idle')
  assert(next(state.kernel.pending_cells) == nil)
end)

h.run_test('reload updates the shadow language along with the notebook metadata', function()
  local state, path = notebook()
  local nb = vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
  nb.metadata.language_info.name = 'julia'
  vim.fn.writefile({ vim.json.encode(nb) }, path)
  local old_path = state.shadow_path
  vim.cmd('edit!')
  h.assert_eq(vim.b[state.facade_buf].ipynb_language, 'julia')
  h.assert_eq(vim.bo[state.shadow_buf].filetype, 'julia')
  assert(state.shadow_path:match('%.jl$') and vim.fn.filereadable(old_path) == 0)
end)

h.run_test('a queued diagnostic update survives shadow teardown', function()
  local state = notebook()
  local pending = {}
  local schedule = vim.schedule
  vim.schedule = function(fn) table.insert(pending, fn) end
  local ok, err = pcall(api.nvim_exec_autocmds, 'DiagnosticChanged', { buffer = state.shadow_buf })
  vim.schedule = schedule
  assert(ok, err)
  assert(#pending > 0)
  require('ipynb.lsp.shadow').remove(state)
  for _, fn in ipairs(pending) do fn() end
end)

if h.summary() then vim.cmd('qa!') else vim.cmd('cquit 1') end
