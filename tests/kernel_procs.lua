-- Helpers for tests that start real Jupyter kernels and track their processes.
local M = {}

M.python = vim.env.IPYNB_TEST_PYTHON or vim.fn.exepath('python3')

---Whether real kernels can run here: a Python with jupyter_client and
---ipykernel, and pgrep to find the kernel under its bridge.
---@return boolean ok, string|nil reason
function M.available()
  if vim.fn.has('win32') == 1 then
    return false, 'POSIX process groups and signals only'
  end
  if vim.fn.executable('pgrep') ~= 1 then
    return false, 'pgrep not found'
  end
  if M.python == '' then
    return false, 'python3 not found'
  end
  local res = vim.system({ M.python, '-c', 'import jupyter_client, ipykernel' }):wait()
  if res.code ~= 0 then
    return false, M.python .. ' lacks jupyter_client/ipykernel'
  end
  return true
end

-- Holds the GIL for 10 minutes: ctypes.PyDLL calls keep it, so none of the
-- kernel's Python threads run, including ipykernel's parent poller that would
-- otherwise exit the kernel once its bridge is gone. A stand-in for a C
-- extension stuck while holding the GIL (e.g. blocked writing to a full pipe).
M.WEDGE = 'import ctypes; ctypes.PyDLL(None).sleep(600)'

---@param pid integer
---@return boolean
function M.alive(pid)
  return vim.uv.kill(pid, 0) == 0
end

---Wait for a process to exit.
---@param pid integer
---@param timeout_ms integer
---@return boolean exited
function M.wait_exit(pid, timeout_ms)
  return vim.wait(timeout_ms, function()
    return not M.alive(pid)
  end, 50)
end

---@param pid integer
---@return integer[]
function M.children(pid)
  local res = vim.system({ 'pgrep', '-P', tostring(pid) }, { text = true }):wait()
  local pids = {}
  for line in (res.stdout or ''):gmatch('%d+') do
    pids[#pids + 1] = tonumber(line)
  end
  return pids
end

---Write a notebook whose first cell wedges the kernel.
---@return string path
function M.write_wedge_notebook()
  local path = vim.fn.tempname() .. '.ipynb'
  vim.fn.writefile({
    vim.json.encode({
      nbformat = 4,
      nbformat_minor = 5,
      metadata = vim.empty_dict(),
      cells = {
        {
          cell_type = 'code',
          id = 'wedge',
          metadata = vim.empty_dict(),
          execution_count = vim.NIL,
          outputs = {},
          source = { M.WEDGE },
        },
      },
    }),
  }, path)
  return path
end

---Start a kernel for the notebook and run its first cell to wedge it.
---@param state NotebookState
---@return integer bridge_pid, integer kernel_pid
function M.start_wedged_kernel(state)
  local kernel = require('ipynb.kernel')
  assert(kernel.connect(state, { python_path = M.python }), 'Kernel should start')
  assert(vim.wait(30000, function()
    return state.kernel and state.kernel.connected
  end, 50), 'Kernel should connect')

  local bridge_pid = vim.fn.jobpid(state.kernel.job_id)
  local kids = M.children(bridge_pid)
  assert(#kids == 1, 'Bridge should have exactly one kernel process, got ' .. #kids)

  assert(kernel.execute(state, 1), 'Wedge cell should reach the kernel')
  -- Let the kernel pick the cell up and enter the GIL-holding call.
  vim.wait(1500)
  return bridge_pid, kids[1]
end

return M
