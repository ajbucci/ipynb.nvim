-- Runs in a child nvim (-u tests/minimal_init.lua): opens a notebook, starts
-- a wedged kernel, writes "<bridge pid> <kernel pid>" to IPYNB_TEST_PID_FILE,
-- then quits (IPYNB_TEST_THEN=quit) or waits to be killed (=wait).
local procs = require('tests.kernel_procs')

vim.cmd('edit ' .. vim.fn.fnameescape(vim.env.IPYNB_TEST_NOTEBOOK))
vim.wait(100)
local bridge_pid, kernel_pid = procs.start_wedged_kernel(require('ipynb.state').get())
vim.fn.writefile({ bridge_pid .. ' ' .. kernel_pid }, vim.env.IPYNB_TEST_PID_FILE)

if vim.env.IPYNB_TEST_THEN == 'quit' then
  vim.cmd('qa!')
else
  vim.wait(120000, function()
    return false
  end, 1000)
  vim.cmd('cquit 3')
end
