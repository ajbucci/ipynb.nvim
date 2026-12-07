-- ipynb/lsp/request.lua - Core LSP request proxying
-- Wraps vim.lsp.buf_request, buf_request_all, get_clients, etc.
-- Provides hook system for other modules to intercept specific methods

local M = {}

local util = require('ipynb.lsp.util')
local completion = require('ipynb.lsp.completion')
local uri_mod = require('ipynb.lsp.uri')

-- Interceptors registered by other modules (e.g., format)
-- Key: LSP method name, Value: array of handler functions
local interceptors = {}

local function preserve_shadow_handler_context(method)
  return method == 'textDocument/diagnostic' or method == 'workspace/diagnostic'
end

-- Hover validates the response against the window where the request started.
-- Keep the server's character offsets (each client negotiates its own encoding)
-- and undo only the line offset that we added on the way to the shadow buffer.
local function hover_handler(bufnr, line_offset, handler)
  local version = vim.lsp.util.buf_versions[bufnr]
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local uri = vim.uri_from_bufnr(bufnr)

  local function local_context(ctx)
    if not ctx then
      return nil
    end
    ctx = vim.deepcopy(ctx)
    ctx.bufnr = bufnr
    ctx.version = version
    if type(ctx.params) == 'table' then
      if ctx.params.textDocument then
        ctx.params.textDocument.uri = uri
      end
      if ctx.params.position then
        ctx.params.position.line = ctx.params.position.line - line_offset
      end
    end
    return ctx
  end

  return function(results, ctx, config)
    for _, response in pairs(results) do
      response.context = local_context(response.context)
      local range = response.result and response.result.range
      if range then
        if range.start.line < line_offset or range['end'].line >= line_offset + line_count then
          -- The optional highlight may span more than the visible cell.
          response.result.range = nil
        else
          range.start.line = range.start.line - line_offset
          range['end'].line = range['end'].line - line_offset
        end
      end
    end
    return handler(results, local_context(ctx), config)
  end
end

local function is_cell_completion(ctx, method)
  return ctx.is_edit_buf and (method == 'textDocument/completion' or method == 'completionItem/resolve')
end

local function needs_client_context(ctx, method)
  return is_cell_completion(ctx, method)
    or (method == 'textDocument/references' and ctx.state and not ctx.is_shadow_buf)
end

-- The shadow buffer can be hidden for its entire lifetime, so Neovim may
-- have no diagnostic for the facade cursor when it builds CodeActionParams.
local function needs_action_diagnostics(client, params)
  local context = params.context
  if not context or next(context.diagnostics or {}) then return false end
  local configured = require('ipynb.config').get().codeActions[client.name] or {}
  for kind, mode in pairs(configured) do
    if mode and (kind == 'quickfix' or vim.startswith(kind, 'quickfix.')) then
      if not context.only then return true end
      for _, requested in ipairs(context.only) do
        local key = require('ipynb.config').action_kind(client.name, requested)
        if kind == key or vim.startswith(kind, key .. '.') then return true end
      end
    end
  end
  return false
end

local function action_diagnostics(params, diagnostics)
  local function before(a, b)
    return a.line < b.line or (a.line == b.line and a.character <= b.character)
  end
  return vim.tbl_filter(function(diagnostic)
    return before(diagnostic.range.start, params.range['end']) and before(params.range.start, diagnostic.range['end'])
  end, diagnostics)
end

---Register an interceptor for a specific LSP method
---Handler signature: handler(ctx, method, params, orig_handler, client, req_bufnr) -> handled, req_id
---@param method string LSP method name (e.g., 'textDocument/formatting')
---@param handler function Interceptor function
function M.register_interceptor(method, handler)
  interceptors[method] = interceptors[method] or {}
  table.insert(interceptors[method], handler)
end

-- Some pickers build params in the notebook window, then omit the request
-- buffer when dispatching asynchronously from the cell editor.
local position_buffers = setmetatable({}, { __mode = 'k' })
local wrapped_clients = setmetatable({}, { __mode = 'k' })

---Wrap a client's methods to redirect buffer checks/requests to shadow buffer
---@param client table LSP client
---@param shadow_buf number Shadow buffer number
local function wrap_client(client, shadow_buf)
  if wrapped_clients[client] then
    return
  end
  wrapped_clients[client] = true

  local state_mod = require('ipynb.state')

  -- Wrap supports_method to redirect buffer checks to shadow buffer
  local orig_supports_method = client.supports_method
  client.supports_method = function(self_or_method, method_or_bufnr, bufnr_arg)
    local method, bufnr

    -- Detect calling convention (method style vs deprecated function style)
    if self_or_method == client or (type(self_or_method) == 'table' and getmetatable(self_or_method)) then
      method = method_or_bufnr
      bufnr = bufnr_arg
    else
      method = self_or_method
      bufnr = method_or_bufnr
    end

    -- Handle deprecated {bufnr = N} table form
    if type(bufnr) == 'table' then
      bufnr = bufnr.bufnr
    end

    -- Redirect edit/facade buffer checks to shadow buffer
    if bufnr then
      bufnr = util.resolve_bufnr(bufnr)
      local ctx = util.get_buffer_context(bufnr, state_mod)
      if ctx.state and ctx.state.shadow_buf == shadow_buf then
        bufnr = shadow_buf
      end
    end

    return orig_supports_method(client, method, bufnr)
  end

  -- Wrap client.request to intercept LSP requests
  local orig_request = client.request
  client.request = function(self, method, params, handler, req_bufnr)
    -- Resolve the buffer number
    local bufnr = util.resolve_bufnr(req_bufnr)
    if method == 'textDocument/references' and (not req_bufnr or req_bufnr == 0) then
      bufnr = position_buffers[params] or bufnr
    end
    local ctx = util.get_buffer_context(bufnr, state_mod)
    local state = ctx.state

    if state and state.shadow_buf and vim.api.nvim_buf_is_valid(state.shadow_buf) then
      -- Check for registered interceptors
      local handlers = interceptors[method]
      if handlers then
        for _, interceptor in ipairs(handlers) do
          local handled, req_id = interceptor(ctx, method, params, handler, self, req_bufnr)
          if handled then
            return handled, req_id
          end
        end
      end

      if is_cell_completion(ctx, method) then
        return completion.request_from_cell(self, orig_request, state, method, params, handler)
      end

      if method == 'textDocument/codeAction' and state.edit_state then
        require('ipynb.edit').sync_edit(state, vim.fn.mode():match('^[iR]') ~= nil)
      end

      if method == 'textDocument/references' then
        state.reference_origin = not ctx.is_shadow_buf and state.edit_state and { edit = state.edit_state } or nil
        if ctx.is_edit_buf then
          require('ipynb.edit').sync_edit(state, vim.fn.mode():match('^[iR]') ~= nil)
        end
      end

      -- Rewrite params to point to shadow buffer
      params = util.rewrite_params(params, state, ctx.is_edit_buf, ctx.line_offset)

      -- Only the individual client reply identifies the server that offered an action.
      local tick = method == 'textDocument/codeAction' and vim.api.nvim_buf_get_changedtick(state.facade_buf)

      -- Wrap handler to rewrite URIs and context bufnr back to facade
      -- When handler is nil, vim.lsp uses the global handler - we need to wrap that too
      local orig_handler = handler or vim.lsp.handlers[method]
      if orig_handler then
        handler = function(err, result, hctx, config)
          if method == 'textDocument/codeAction' and type(result) == 'table' then
            result = require('ipynb.lsp.workspace').code_actions(self.name, result, tick)
          else
            result = uri_mod.rewrite_result_uris(result, state, method)
          end
          if hctx and not preserve_shadow_handler_context(method) then
            hctx = vim.deepcopy(hctx)
            hctx.bufnr = state.facade_buf
          end
          return orig_handler(err, result, hctx, config)
        end
      end

      if method == 'textDocument/codeAction' and type(params) == 'table' and needs_action_diagnostics(self, params) then
        local namespace = vim.lsp.diagnostic.get_namespace(self.id)
        local pushed = {}
        for _, diagnostic in ipairs(vim.diagnostic.get(state.shadow_buf, { namespace = namespace })) do
          local original = vim.tbl_get(diagnostic, 'user_data', 'lsp')
          if original then table.insert(pushed, original) end
        end
        params.context.diagnostics = action_diagnostics(params, pushed)
        if #params.context.diagnostics == 0 and self:supports_method('textDocument/diagnostic', state.shadow_buf) then
          return orig_request(self, 'textDocument/diagnostic', { textDocument = params.textDocument }, function(err, report, hctx)
            if err or state_mod.get_by_facade(state.facade_buf) ~= state
              or vim.api.nvim_buf_get_changedtick(state.facade_buf) ~= tick then
              if handler then handler(err, {}, hctx) end
              return
            end
            params.context.diagnostics = action_diagnostics(params, report and report.items or {})
            local sent = orig_request(self, method, params, handler, state.shadow_buf)
            if not sent and handler then handler(nil, {}, hctx) end
          end, state.shadow_buf)
        end
      end

      -- Make request to shadow buffer
      req_bufnr = state.shadow_buf
    end

    return orig_request(self, method, params, handler, req_bufnr)
  end
end

---Install the core LSP request wrappers
function M.install()
  local state_mod = require('ipynb.state')

  -- Store original functions
  local orig_buf_request = vim.lsp.buf_request
  local orig_buf_request_all = vim.lsp.buf_request_all
  local orig_get_clients = vim.lsp.get_clients
  local orig_make_position_params = vim.lsp.util.make_position_params
  local orig_make_text_document_params = vim.lsp.util.make_text_document_params
  local orig_buf_detach_client = vim.lsp.buf_detach_client

  -- Wrap buf_detach_client to suppress warnings for facade/edit buffers
  -- (plugins like VenvSelect try to detach from buffers that were never attached)
  vim.lsp.buf_detach_client = function(bufnr, client_id)
    bufnr = util.resolve_bufnr(bufnr)

    -- Silently ignore our custom URI scheme buffers - they never have LSP attached
    local buf_name = vim.api.nvim_buf_get_name(bufnr)
    if buf_name:match('^nb://') then
      return false
    end

    local ctx = util.get_buffer_context(bufnr, state_mod)
    -- Silently ignore detach for our facade/edit buffers (they're not really attached)
    if ctx.state and not ctx.is_shadow_buf then
      return false
    end

    return orig_buf_detach_client(bufnr, client_id)
  end

  -- Wrap make_position_params to handle edit/facade buffer -> shadow buffer URI translation
  -- This is called by vim.lsp.buf.* functions to build request params
  -- NOTE: Line translation is handled by buf_request/buf_request_all, not here (to avoid double-translation)
  vim.lsp.util.make_position_params = function(win, offset_encoding)
    local params = orig_make_position_params(win, offset_encoding)

    local bufnr = vim.api.nvim_win_get_buf(win or 0)

    -- Check edit buffer first (original behavior)
    local state = state_mod.get_from_edit_buf(bufnr)
    if state and state.edit_state and state.shadow_path then
      params = vim.deepcopy(params)
      params.textDocument.uri = vim.uri_from_fname(state.shadow_path)
      return params
    end

    -- Check facade buffer (new behavior for K in facade)
    state = state_mod.get_by_facade(bufnr)
    if state and state.shadow_path then
      params = vim.deepcopy(params)
      params.textDocument.uri = vim.uri_from_fname(state.shadow_path)
      position_buffers[params] = bufnr
      return params
    end

    return params
  end

  -- Wrap make_text_document_params for edit/facade buffer -> shadow buffer translation
  vim.lsp.util.make_text_document_params = function(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    local params = orig_make_text_document_params(bufnr)

    -- Check edit buffer first
    local state = state_mod.get_from_edit_buf(bufnr)
    if state and state.shadow_path then
      params.uri = vim.uri_from_fname(state.shadow_path)
      return params
    end

    -- Check facade buffer
    state = state_mod.get_by_facade(bufnr)
    if state and state.shadow_path then
      params.uri = vim.uri_from_fname(state.shadow_path)
      return params
    end

    return params
  end

  -- Wrap buf_request (core interception - all vim.lsp.buf.* functions use this)
  -- Handles facade, edit, and shadow buffers, proxying to shadow buffer
  vim.lsp.buf_request = function(bufnr, method, params, handler, on_unsupported)
    bufnr = util.resolve_bufnr(bufnr)
    local ctx = util.get_buffer_context(bufnr, state_mod)
    -- Preserve the originating buffer until the individual client request.
    if needs_client_context(ctx, method) then
      return orig_buf_request(bufnr, method, params, handler, on_unsupported)
    end
    local state = ctx.state

    if state and state.shadow_buf and vim.api.nvim_buf_is_valid(state.shadow_buf) then
      params = util.rewrite_params(params, state, ctx.is_edit_buf, ctx.line_offset)

      -- Wrap handler to rewrite URIs and context bufnr back to facade
      -- When handler is nil, vim.lsp uses the global handler - we need to wrap that too
      local orig_handler = handler or vim.lsp.handlers[method]
      if orig_handler then
        handler = function(err, result, hctx, config)
          result = uri_mod.rewrite_result_uris(result, state, method)
          if hctx and not preserve_shadow_handler_context(method) then
            hctx = vim.deepcopy(hctx)
            hctx.bufnr = state.facade_buf
          end
          return orig_handler(err, result, hctx, config)
        end
      end

      local target_buf = ctx.is_shadow_buf and bufnr or state.shadow_buf
      return orig_buf_request(target_buf, method, params, handler, on_unsupported)
    end

    return orig_buf_request(bufnr, method, params, handler, on_unsupported)
  end

  -- Wrap buf_request_all (multi-client requests)
  -- Handles facade, edit, and shadow buffers
  vim.lsp.buf_request_all = function(bufnr, method, params, handler)
    bufnr = util.resolve_bufnr(bufnr)
    local ctx = util.get_buffer_context(bufnr, state_mod)
    -- Preserve the originating buffer until the individual client request.
    if needs_client_context(ctx, method) then
      return orig_buf_request_all(bufnr, method, params, handler)
    end
    local state = ctx.state

    if state and state.shadow_buf and vim.api.nvim_buf_is_valid(state.shadow_buf) then
      params = util.rewrite_params(params, state, ctx.is_edit_buf, ctx.line_offset)

      if method == 'textDocument/hover' and handler and not ctx.is_shadow_buf then
        local on_hover = hover_handler(bufnr, ctx.line_offset, handler)
        return orig_buf_request_all(state.shadow_buf, method, params, on_hover)
      end

      -- Wrap handler to rewrite URIs and context bufnr back to facade
      -- When handler is nil, vim.lsp uses the global handler - we need to wrap that too
      local orig_handler = handler or vim.lsp.handlers[method]
      if orig_handler then
        handler = function(results, hctx, config)
          for _, resp in pairs(results) do
            if resp.result then
              resp.result = uri_mod.rewrite_result_uris(resp.result, state, method)
            end
          end
          if hctx and not preserve_shadow_handler_context(method) then
            hctx = vim.deepcopy(hctx)
            hctx.bufnr = state.facade_buf
          end
          return orig_handler(results, hctx, config)
        end
      end

      local target_buf = ctx.is_shadow_buf and bufnr or state.shadow_buf
      return orig_buf_request_all(target_buf, method, params, handler)
    end

    return orig_buf_request_all(bufnr, method, params, handler)
  end

  -- Wrap get_clients to redirect facade/edit buffer queries to shadow buffer
  -- Returns shadow buffer's clients so vim.lsp.buf.* functions work
  vim.lsp.get_clients = function(filter)
    filter = filter or {}
    local bufnr = filter.bufnr

    if bufnr then
      bufnr = util.resolve_bufnr(bufnr)
      local ctx = util.get_buffer_context(bufnr, state_mod)
      local state = ctx.state

      if state and state.shadow_buf and vim.api.nvim_buf_is_valid(state.shadow_buf) then
        -- Redirect to shadow buffer
        filter = vim.tbl_extend('force', filter, { bufnr = state.shadow_buf })
        local clients = orig_get_clients(filter)
        for _, client in ipairs(clients) do
          wrap_client(client, state.shadow_buf)
        end
        return clients
      end
    end

    return orig_get_clients(filter)
  end
end

return M
