-- Workspace edits aimed at a notebook's generated document cannot be applied
-- as ordinary file edits. Reject the whole operation before changing any file.
local M = {}

local function is_shadow_uri(uri)
  if type(uri) ~= 'string' or not vim.startswith(uri, 'file:') then return false end
  local path = vim.uri_to_fname(uri)
  local state = require('ipynb.state').get_by_path(path)
  return state ~= nil and state.shadow_path == path
end

local function targets_shadow(edit)
  for uri in pairs(edit.changes or {}) do
    if is_shadow_uri(uri) then return true end
  end
  for _, change in ipairs(edit.documentChanges or {}) do
    if is_shadow_uri(change.textDocument and change.textDocument.uri)
      or is_shadow_uri(change.uri) or is_shadow_uri(change.oldUri) or is_shadow_uri(change.newUri) then
      return true
    end
  end
  return false
end

local config = require('ipynb.config')
local states = require('ipynb.state')
local command = 'ipynb.codeAction'

local function rules_for(server)
  return config.get().codeActions[server] or {}
end

local function valid_mode(mode)
  return mode == 'each_cell' or mode == 'whole_notebook'
end

function M.code_actions(server, actions, tick)
  local rules = rules_for(server)
  local allowed = {}
  for _, action in ipairs(actions) do
    if valid_mode(rules[config.action_kind(server, action.kind)]) and not action.disabled and not action.command then
      table.insert(allowed, {
        title = action.title, kind = action.kind, command = command,
        arguments = { { kind = action.kind, title = action.title, tick = tick } },
      })
    end
  end
  return allowed
end

function M.install()
  local runner = require('ipynb.lsp.document_actions')
  vim.lsp.commands[command] = function(cmd, ctx)
    local target = cmd.arguments[1]
    local buf = ctx.bufnr
    local state = states.get_by_facade(buf) or states.get_from_edit_buf(buf) or states.get_by_shadow(buf)
    local client = vim.lsp.get_client_by_id(ctx.client_id)
    local mode = client and rules_for(client.name)[config.action_kind(client.name, target.kind)]
    if state and valid_mode(mode) then
      runner.run(state, client, target.kind, mode, target.title, target.tick)
    end
  end

  local code_action = vim.lsp.buf.code_action
  vim.lsp.buf.code_action = function(opts)
    local only = opts and opts.context and opts.context.only
    local kind = only and #only == 1 and only[1]
    local buf = vim.api.nvim_get_current_buf()
    local state = states.get_by_facade(buf) or states.get_from_edit_buf(buf)
    if state and kind then
      -- A dedicated source-action shortcut can start without a menu.
      local requested = kind:gsub('^notebook%.', '')
      if requested:match('^source%.[^.]+') then
        local matches = {}
        for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf, method = 'textDocument/codeAction' })) do
          local key = config.action_kind(client.name, requested)
          for offered, mode in pairs(rules_for(client.name)) do
            if valid_mode(mode) and (offered == key or vim.startswith(offered, key .. '.')) then
              table.insert(matches, { client = client, kind = offered == key and requested or offered, mode = mode })
            end
          end
        end
        if #matches == 1 and opts.apply and not opts.filter then
          local selected = matches[1]
          return runner.run(state, selected.client, selected.kind, selected.mode)
        elseif #matches == 0 then
          local label = requested:match('^source%.fixAll') and 'Fix All' or requested
          vim.notify(label .. ' is unsupported in notebooks', vim.log.levels.INFO)
          return
        end
      end
    end
    return code_action(opts)
  end

  local apply = vim.lsp.util.apply_workspace_edit
  vim.lsp.util.apply_workspace_edit = function(edit, ...)
    if targets_shadow(edit) then
      error('This workspace edit cannot safely edit notebook cells', 0)
    end
    return apply(edit, ...)
  end
end

return M
