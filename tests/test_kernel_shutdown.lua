-- Kernels must not outlive their notebook or nvim. jupyter_client starts each
-- kernel in its own session, so signals to the bridge never reach it, and a
-- kernel stuck holding the GIL cannot notice its bridge is gone. Every way a
-- notebook or nvim goes away must therefore kill the kernel explicitly.
-- Uses real kernels; skipped without a Python that has jupyter_client and
-- ipykernel (set IPYNB_TEST_PYTHON to choose one).
-- Run: nvim --headless -u tests/minimal_init.lua -l tests/test_kernel_shutdown.lua

local h = require('tests.helpers')
local procs = require('tests.kernel_procs')
local kernel = require('ipynb.kernel')
local tests_dir = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')

print(string.rep('=', 60))
print('Running kernel shutdown tests')
print(string.rep('=', 60))

local ok, reason = procs.available()
if not ok then
  print('SKIP: ' .. reason)
  vim.cmd('qa!')
  return
end

-- Kill whatever a failing test leaves behind, so no run leaks processes.
local spawned = {}
local function track(...)
  for _, pid in ipairs({ ... }) do
    spawned[#spawned + 1] = pid
  end
end
local function kill_leftovers()
  for _, pid in ipairs(spawned) do
    if procs.alive(pid) then
      vim.uv.kill(pid, 'sigkill')
    end
  end
  spawned = {}
end

local function open_wedged()
  h.close_all_notebooks()
  local state = h.open_notebook_path(procs.write_wedge_notebook())
  local bridge_pid, kernel_pid = procs.start_wedged_kernel(state)
  track(bridge_pid, kernel_pid)
  return state, bridge_pid, kernel_pid
end

local function assert_stopped(bridge_pid, kernel_pid)
  h.assert_true(procs.wait_exit(kernel_pid, 10000), 'The kernel should be stopped')
  h.assert_true(procs.wait_exit(bridge_pid, 10000), 'The bridge should exit')
end

local function run(name, fn)
  h.run_test(name, function()
    local fn_ok, err = xpcall(fn, debug.traceback)
    kill_leftovers()
    assert(fn_ok, err)
  end)
end

run('shutdown_stops_a_wedged_kernel', function()
  local state, bridge_pid, kernel_pid = open_wedged()
  kernel.shutdown(state)
  assert_stopped(bridge_pid, kernel_pid)
end)

run('closing_the_notebook_stops_its_kernel', function()
  local state, bridge_pid, kernel_pid = open_wedged()
  vim.cmd('bwipeout! ' .. state.facade_buf)
  assert_stopped(bridge_pid, kernel_pid)
end)

-- The old bridge exits after shutdown returns; if a new kernel is started in
-- the meantime, the old bridge's exit must not detach the new one.
run('starting_a_kernel_right_after_shutdown_keeps_it_attached', function()
  local state, old_bridge, old_kernel = open_wedged()
  kernel.shutdown(state)
  assert(kernel.connect(state, { python_path = procs.python }), 'A new kernel should start')
  assert(vim.wait(30000, function()
    return state.kernel.connected and state.kernel.job_id ~= nil
  end, 50), 'The new kernel should connect')
  local job = state.kernel.job_id
  local new_bridge = vim.fn.jobpid(job)
  track(new_bridge, unpack(procs.children(new_bridge)))
  assert_stopped(old_bridge, old_kernel)
  vim.wait(200) -- let the old bridge's exit callback run

  h.assert_eq(state.kernel.job_id, job, 'The new bridge should stay attached')
  h.assert_true(state.kernel.connected, 'The new kernel should stay connected')
  local new_kernel = procs.children(new_bridge)[1]
  kernel.shutdown(state)
  assert_stopped(new_bridge, new_kernel)
end)

-- jobstop and nvim's own job cleanup on exit send SIGTERM to the bridge.
run('sigterm_to_the_bridge_stops_its_kernel', function()
  local _, bridge_pid, kernel_pid = open_wedged()
  vim.uv.kill(bridge_pid, 'sigterm')
  assert_stopped(bridge_pid, kernel_pid)
end)

-- Run a child nvim with a wedged kernel, then quit it or kill it.
local function child_nvim(then_action)
  local pid_file = vim.fn.tempname()
  local child = vim.system({
    vim.v.progpath, '--headless', '-u', tests_dir .. '/minimal_init.lua',
    '-l', tests_dir .. '/fixtures/kernel_shutdown_child.lua',
  }, {
    cwd = vim.fn.fnamemodify(tests_dir, ':h'),
    env = {
      IPYNB_TEST_NOTEBOOK = procs.write_wedge_notebook(),
      IPYNB_TEST_PID_FILE = pid_file,
      IPYNB_TEST_PYTHON = procs.python,
      IPYNB_TEST_THEN = then_action,
    },
  })
  assert(vim.wait(45000, function()
    return vim.fn.filereadable(pid_file) == 1 and #vim.fn.readfile(pid_file) > 0
  end, 100), 'Child nvim should start a wedged kernel')
  local bridge_pid, kernel_pid = vim.fn.readfile(pid_file)[1]:match('(%d+) (%d+)')
  bridge_pid, kernel_pid = tonumber(bridge_pid), tonumber(kernel_pid)
  track(child.pid, bridge_pid, kernel_pid)
  return child, bridge_pid, kernel_pid
end

run('quitting_nvim_stops_its_kernels', function()
  local child, bridge_pid, kernel_pid = child_nvim('quit')
  h.assert_eq(child:wait(15000).code, 0, 'Child nvim should quit cleanly')
  assert_stopped(bridge_pid, kernel_pid)
end)

-- A crashed nvim closes the bridge's stdin without running any autocmds.
run('a_killed_nvim_stops_its_kernels', function()
  local child, bridge_pid, kernel_pid = child_nvim('wait')
  child:kill('sigkill')
  child:wait(5000)
  assert_stopped(bridge_pid, kernel_pid)
end)

-- A kernel attached with :NotebookKernelConnect belongs to someone else:
-- closing the notebook must leave it running.
run('closing_the_notebook_keeps_a_connected_kernel', function()
  local lines = {}
  local owner = vim.system({
    procs.python, '-c', table.concat({
      'import time, jupyter_client',
      'km = jupyter_client.KernelManager()',
      'km.start_kernel()',
      'print(km.connection_file, km.provisioner.process.pid, flush=True)',
      'time.sleep(120)',
    }, '\n'),
  }, {
    text = true,
    stdout = function(_, data)
      lines[#lines + 1] = data
    end,
  })
  track(owner.pid)
  assert(vim.wait(30000, function()
    return table.concat(lines):match('%d+%s*$') ~= nil
  end, 50), 'Owner should start a kernel')
  local connection_file, kernel_pid = table.concat(lines):match('(%S+) (%d+)')
  kernel_pid = tonumber(kernel_pid)
  track(kernel_pid)

  h.close_all_notebooks()
  local state = h.open_notebook_path(procs.write_wedge_notebook())
  assert(kernel.connect(state, { python_path = procs.python, connection_file = connection_file }))
  assert(vim.wait(30000, function()
    return state.kernel and state.kernel.connected
  end, 50), 'Notebook should attach to the kernel')
  local bridge_pid = vim.fn.jobpid(state.kernel.job_id)
  track(bridge_pid)

  vim.cmd('bwipeout! ' .. state.facade_buf)
  h.assert_true(procs.wait_exit(bridge_pid, 10000), 'The bridge should exit')
  vim.wait(1000)
  h.assert_true(procs.alive(kernel_pid), 'A kernel the notebook only connected to should keep running')
  owner:kill('sigkill')
end)

if h.summary() then
  vim.cmd('qa!')
else
  vim.cmd('cquit 1')
end
