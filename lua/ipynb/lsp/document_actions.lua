-- Run a selected action against separate code-cell documents or the combined
-- notebook shadow. All edits are staged before changing the notebook.
local M = {}
local api = vim.api
local config = require('ipynb.config')

function M.run(state, client, kind, mode, title, offered_tick)
  local key = config.action_kind(client.name, kind)
  local edit = require('ipynb.edit')
  edit.sync_edit(state, vim.fn.mode():match('^[iR]') ~= nil)
  local tick = api.nvim_buf_get_changedtick(state.facade_buf)
  if offered_tick and tick ~= offered_tick then
    vim.notify('The notebook changed; request the action again', vim.log.levels.INFO)
    return
  end

  local scratch = api.nvim_create_buf(false, true)
  local docs, updates = {}, {}
  if mode == 'each_cell' then
    local ext = vim.fn.fnamemodify(state.shadow_path, ':e')
    for i, cell in ipairs(state.cells) do
      if cell.type == 'code' and cell.source ~= '' then
        -- Use a project-local URI for server configuration and module lookup.
        -- didOpen carries the live text; these documents have no file on disk.
        local path = ('%s.cell-%d-%s.%s'):format(state.facade_path, scratch, cell.id, ext)
        table.insert(docs, { uri = vim.uri_from_fname(path), cell = i, version = 1 })
      end
    end
  else
    require('ipynb.lsp.shadow').flush_shadow_write(state)
    docs[1] = { uri = vim.uri_from_fname(state.shadow_path), version = vim.lsp.util.buf_versions[state.shadow_buf] }
  end

  local opened, diagnostic_buf, timer, finished
  local function close_document()
    if opened then
      client:notify('textDocument/didClose', { textDocument = { uri = opened } })
      opened = nil
    end
    if diagnostic_buf then
      api.nvim_buf_delete(diagnostic_buf, { force = true })
      diagnostic_buf = nil
    end
  end
  local function finish(reason)
    if finished then return end
    finished = true
    close_document()
    if timer and not timer:is_closing() then timer:close() end
    api.nvim_buf_delete(scratch, { force = true })
    if reason then vim.notify(tostring(reason), vim.log.levels.WARN) end
  end
  local function current()
    if require('ipynb.state').get_by_facade(state.facade_buf) ~= state then
      finish()
      return false
    end
    edit.sync_edit(state, vim.fn.mode():match('^[iR]') ~= nil)
    if api.nvim_buf_get_changedtick(state.facade_buf) ~= tick then
      finish('The notebook changed; run the action again')
      return false
    end
    return true
  end

  local function request(method, params, callback)
    timer = vim.defer_fn(function() finish('Code action request timed out') end, 10000)
    local sent = client:request(method, params, function(err, result)
      if finished then return end
      timer:close()
      timer = nil
      if err then return finish(err.message) end
      if not current() then return end
      local ok, failure = pcall(callback, result)
      if not ok then finish(failure) end
    end, scratch)
    if not sent then finish('Language server could not accept the request') end
  end

  local function process(index)
    close_document()
    local doc = docs[index]
    if not doc then
      require('ipynb.lsp.cell_edits').apply(state, updates)
      return finish()
    end
    local lines
    if doc.cell then
      local source = state.cells[doc.cell].source
      doc.synthetic_eol = source:sub(-1) ~= '\n'
      if doc.synthetic_eol then source = source .. '\n' end
      lines = vim.split(source, '\n', { plain = true })
    else
      lines = api.nvim_buf_get_lines(state.shadow_buf, 0, -1, false)
    end
    api.nvim_buf_set_lines(scratch, 0, -1, false, lines)
    local last = #lines - 1
    local range = { start = { line = 0, character = 0 }, ['end'] = {
      line = last, character = vim.lsp.util.character_offset(scratch, last, #lines[#lines], client.offset_encoding),
    } }
    local function stage(action)
      assert(action and action.edit and not action.command and not action.disabled, 'Action requires a text edit')
      require('ipynb.lsp.action_edits').stage(state, doc, action.edit, client, scratch, updates)
      process(index + 1)
    end
    local function ask(diagnostics)
      request('textDocument/codeAction', {
        textDocument = { uri = doc.uri }, range = range, context = { only = { kind }, diagnostics = diagnostics },
      }, function(actions)
        local selected
        for _, action in ipairs(actions or {}) do
          if config.action_kind(client.name, action.kind) == key and not action.disabled and not action.command and (not title or action.title == title) then
            assert(not selected, 'Several actions matched; notebook edits were discarded')
            selected = action
          end
        end
        if not selected then return process(index + 1) end
        if selected.edit then return stage(selected) end
        request('codeAction/resolve', selected, stage)
      end)
    end
    local quickfix = key == 'quickfix' or vim.startswith(key, 'quickfix.')
    local pull = quickfix and client:supports_method('textDocument/diagnostic')
    local wait_for_push = quickfix and not pull and doc.cell
    if wait_for_push then
      -- Neovim drops an empty diagnostic report if its URI has no buffer.
      -- Register before didOpen so an immediate report is also observed.
      diagnostic_buf = api.nvim_create_buf(false, true)
      api.nvim_buf_set_name(diagnostic_buf, vim.uri_to_fname(doc.uri))
      api.nvim_buf_set_lines(diagnostic_buf, 0, -1, false, lines)
      local ns = vim.lsp.diagnostic.get_namespace(client.id)
      timer = vim.defer_fn(function() finish('Timed out waiting for cell diagnostics') end, 10000)
      api.nvim_create_autocmd('DiagnosticChanged', {
        buffer = diagnostic_buf,
        callback = function(event)
          if finished then return true end
          local report = event.data.diagnostics
          if report[1] and report[1].namespace ~= ns then return end
          timer:close()
          timer = nil
          local diagnostics = {}
          for _, d in ipairs(report) do
            local original = vim.tbl_get(d, 'user_data', 'lsp')
            if original then table.insert(diagnostics, original) end
          end
          vim.schedule(function()
            if not finished and current() then ask(diagnostics) end
          end)
          return true
        end,
      })
    end
    if doc.cell then
      local sent = client:notify('textDocument/didOpen', { textDocument = {
        uri = doc.uri, languageId = vim.bo[state.shadow_buf].filetype, version = doc.version, text = table.concat(lines, '\n'),
      } })
      if not sent then return finish('Language server could not open a cell document') end
      opened = doc.uri
    end
    if pull then
      request('textDocument/diagnostic', { textDocument = { uri = doc.uri } }, function(report) ask(report.items or {}) end)
    elseif not wait_for_push then
      local diagnostics = {}
      if not doc.cell then
        for _, d in ipairs(vim.diagnostic.get(state.shadow_buf, { namespace = vim.lsp.diagnostic.get_namespace(client.id) })) do
          local original = vim.tbl_get(d, 'user_data', 'lsp')
          if original then table.insert(diagnostics, original) end
        end
      end
      ask(diagnostics)
    end
  end
  local ok, err = pcall(process, 1)
  if not ok then finish(err) end
end

return M
