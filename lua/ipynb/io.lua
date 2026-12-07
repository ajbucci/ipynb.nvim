-- ipynb/io.lua - File I/O (ipynb ↔ jupytext conversion)

local M = {}

local state_mod = require('ipynb.state')

---Force an empty table to encode as a JSON object ({}) rather than an array ([])
---@param t table|nil
---@return table
local function ensure_dict(t)
  t = t or {}
  if next(t) == nil then
    return vim.empty_dict()
  end
  return t
end

---Create default metadata for a new notebook
---@param kernel_name string|nil Kernel name (default: "python3")
---@return table metadata
function M.default_metadata(kernel_name)
  kernel_name = kernel_name or 'python3'
  return {
    kernelspec = {
      display_name = 'Python 3',
      language = 'python',
      name = kernel_name,
    },
    language_info = {
      name = 'python',
    },
    nbformat = 4,
    nbformat_minor = 5,
  }
end

---Create a default empty notebook structure
---@param kernel_name string|nil Kernel name (default: "python3")
---@return Cell[], table metadata, table<string, boolean> cell_ids
function M.create_empty_notebook(kernel_name)
  local id = state_mod.generate_cell_id()
  local cell_ids = { [id] = true }
  local cells = {
    {
      id = id,
      type = 'code',
      source = '',
      metadata = {},
      outputs = {},
    },
  }
  return cells, M.default_metadata(kernel_name), cell_ids
end

---Parse a .ipynb JSON file into cells
---Auto-upgrades to nbformat 4.5 and ensures all loaded cells have unique IDs
---(per JEP 62), repairing missing or duplicate IDs on read.
---@param path string Path to .ipynb file
---@return Cell[], table metadata, table<string, boolean> cell_ids
---@param json_str? string Contents already read by the caller
function M.read_ipynb(path, json_str)
  json_str = json_str or table.concat(vim.fn.readfile(path), '\n')

  local ok, notebook = pcall(vim.json.decode, json_str)
  if not ok then
    error('Failed to parse notebook JSON: ' .. tostring(notebook))
  end

  -- Assign IDs against a live "already used" set so malformed notebooks with
  -- duplicate IDs are repaired during load. The first valid occurrence wins.
  local existing_ids = {}
  local generated_ids = {}
  local cells = {}
  for _, nb_cell in ipairs(notebook.cells or {}) do
    -- Source can be string or array of strings
    -- Trailing \n on last element means trailing blank line - preserve it
    local source = nb_cell.source
    if type(source) == 'table' then
      source = table.concat(source, '')
    end

    -- Preserve the first valid cell ID, otherwise repair by generating a new one.
    local id = nb_cell.id
    if type(id) ~= 'string' or id == '' or existing_ids[id] then
      id = state_mod.generate_cell_id(existing_ids)
      generated_ids[id] = true
    end
    existing_ids[id] = true

    local cell = {
      id = id,
      type = nb_cell.cell_type or 'code',
      source = source,
      metadata = nb_cell.metadata or {},
      outputs = nb_cell.outputs,
      execution_count = nb_cell.execution_count,
    }
    table.insert(cells, cell)
  end

  -- Extract notebook metadata, preserving ALL fields (Colab, Kaggle, widgets, etc.)
  local default = M.default_metadata()
  local nb_meta = notebook.metadata or {}

  -- Start with all original metadata, then ensure required fields have defaults
  local metadata = vim.tbl_deep_extend('keep', nb_meta, {
    kernelspec = default.kernelspec,
    language_info = default.language_info,
  })

  -- Auto-upgrade to nbformat 4.5 (cell IDs required per JEP 62)
  metadata.nbformat = notebook.nbformat or default.nbformat
  metadata.nbformat_minor = math.max(notebook.nbformat_minor or 0, 5)

  return cells, metadata, existing_ids, generated_ids
end

---Split source string into array of lines (matches nbformat/splitlines behavior)
---@param source string
---@return string[]
local function split_source(source)
  if source == '' then
    return {}
  end

  local source_lines = {}
  local lines = vim.split(source, '\n', { plain = true })

  for i, line in ipairs(lines) do
    if i < #lines then
      -- Not the last element - add newline back
      table.insert(source_lines, line .. '\n')
    elseif line ~= '' then
      -- Last element: only include if non-empty
      -- (empty last element means source ended with \n, already captured above)
      table.insert(source_lines, line)
    end
  end

  return source_lines
end

---Write cells back to .ipynb format
---@param path string Path to write to
---@param cells Cell[]
---@param metadata table|nil Notebook metadata
function M.write_ipynb(path, cells, metadata)
  -- Collect existing IDs for collision avoidance (safety net for missing IDs)
  local existing_ids = {}
  for _, cell in ipairs(cells) do
    if cell.id then
      existing_ids[cell.id] = true
    end
  end

  local nb_cells = {}
  for _, cell in ipairs(cells) do
    local source_lines = split_source(cell.source)

    -- Use existing ID, or generate if missing (safety net)
    local id = cell.id
    if not id then
      id = state_mod.generate_cell_id(existing_ids)
      existing_ids[id] = true
    end

    local nb_cell = {
      id = id,
      cell_type = cell.type,
      source = source_lines,
      metadata = ensure_dict(cell.metadata),
    }

    if cell.type == 'code' then
      nb_cell.outputs = cell.outputs or {}
      nb_cell.execution_count = cell.execution_count
    end

    table.insert(nb_cells, nb_cell)
  end

  local default = M.default_metadata()

  -- Preserve ALL metadata fields (Colab, Kaggle, widgets, custom fields, etc.)
  -- Only nbformat/nbformat_minor are top-level; everything else goes in metadata
  local nb_metadata = {}
  if metadata then
    for k, v in pairs(metadata) do
      if k ~= 'nbformat' and k ~= 'nbformat_minor' then
        nb_metadata[k] = v
      end
    end
  end

  -- Ensure required fields have defaults
  nb_metadata.kernelspec = nb_metadata.kernelspec or default.kernelspec
  nb_metadata.language_info = nb_metadata.language_info or default.language_info

  local notebook = {
    cells = nb_cells,
    metadata = ensure_dict(nb_metadata),
    nbformat = metadata and metadata.nbformat or default.nbformat,
    nbformat_minor = metadata and metadata.nbformat_minor or default.nbformat_minor,
  }

  local json_str = vim.json.encode(notebook)
  -- Pretty format JSON for readability
  json_str = M.pretty_json(json_str)

  vim.fn.writefile(vim.split(json_str, '\n'), path)
  return vim.fn.sha256(json_str .. '\n')
end

---Convert cells to facade format with explicit start/end delimiters
---Uses custom format: # <<ipynb_nvim:code>>, # <<ipynb_nvim:markdown>>, # <<ipynb_nvim:raw>>
---End marker: # <</ipynb_nvim>>
---@param cells Cell[]
---@return string[]
function M.cells_to_jupytext(cells)
  local lines = {}

  for i, cell in ipairs(cells) do
    -- Add blank line between cells (except before first)
    if i > 1 then
      table.insert(lines, '')
    end

    -- Cell start marker
    table.insert(lines, '# <<ipynb_nvim:' .. cell.type .. '>>')

    -- Cell content (no prefix needed - we have explicit end markers)
    local source_lines = vim.split(cell.source, '\n', { plain = true })
    for _, line in ipairs(source_lines) do
      table.insert(lines, line)
    end

    -- Cell end marker
    table.insert(lines, '# <</ipynb_nvim>>')
  end

  -- Add trailing blank line so last cell output can be scrolled into view
  table.insert(lines, '')

  return lines
end

---Parse facade format back into cells
---Custom format: # <<ipynb_nvim:code>>, # <<ipynb_nvim:markdown>>, # <<ipynb_nvim:raw>>
---End marker: # <</ipynb_nvim>>
---@param lines string[]
---@return Cell[]
function M.jupytext_to_cells(lines)
  local cells = {}
  local current_cell = nil
  local content_lines = {}

  local function save_current_cell()
    if current_cell then
      -- Join content lines - trailing newline represents a blank last line
      current_cell.source = table.concat(content_lines, '\n')
      table.insert(cells, current_cell)
    end
  end

  for _, line in ipairs(lines) do
    -- Check for cell start marker: # <<ipynb_nvim:type>>
    local cell_type = line:match('^# <<ipynb_nvim:(%w+)>>$')

    -- Check for cell end marker: # <</ipynb_nvim>>
    local is_end = line:match('^# <</ipynb_nvim>>$')

    if cell_type then
      -- Save previous cell if any
      save_current_cell()

      -- Start new cell
      current_cell = {
        type = cell_type,
        source = '',
        metadata = {},
        outputs = cell_type == 'code' and {} or nil,
      }
      content_lines = {}
    elseif is_end then
      -- End current cell
      save_current_cell()
      current_cell = nil
      content_lines = {}
    elseif current_cell then
      table.insert(content_lines, line)
    end
  end

  -- Save last cell if not properly closed
  save_current_cell()

  return cells
end

---Replace the document of an open notebook in place.
---The kernel's message callbacks hold the state object, so reloading must keep
---it rather than build a new one: a fresh state would strand the kernel.
---@param state NotebookState
---@param cells Cell[]
---@param metadata table
---@param cell_ids table<string, boolean>
---@param generated_ids table<string, boolean> IDs generated on read, not in the file
local function reload_notebook(state, cells, metadata, cell_ids, generated_ids)
  -- An open edit float points at a cell index and line range of the outgoing
  -- document. Unsynced edits in it would have marked the facade modified, so
  -- getting here means the user chose to reload over them.
  require('ipynb.edit').discard(state)
  require('ipynb.images').clear_all_images(state)

  local old_by_id = {}
  for _, cell in ipairs(state.cells) do
    if cell.id then
      old_by_id[cell.id] = cell
    end
  end

  -- A file without cell IDs (nbformat < 4.5, until it is first saved from
  -- here) gets fresh random IDs on every read, which would match nothing and
  -- misroute output from cells still running. Give each such cell the ID of
  -- the next unmatched old cell with the same source, in document order.
  -- Generated IDs were never on disk, so replacing them is safe.
  local unmatched = {}
  for _, cell in ipairs(state.cells) do
    if cell.id and not cell_ids[cell.id] then
      unmatched[#unmatched + 1] = cell
    end
  end
  local next_old = 1
  for _, cell in ipairs(cells) do
    if generated_ids[cell.id] then
      for i = next_old, #unmatched do
        if unmatched[i].source == cell.source then
          cell_ids[cell.id] = nil
          cell.id = unmatched[i].id
          cell_ids[cell.id] = true
          next_old = i + 1
          break
        end
      end
    end
  end

  for _, cell in ipairs(cells) do
    local old = cell.id and old_by_id[cell.id]
    if old then
      cell.execution_state = old.execution_state
      if old.source == cell.source and old.execution_count == cell.execution_count then
        cell.execution_duration_ms = old.execution_duration_ms
      end
      -- Outputs produced since the last save exist only in memory: keep them
      -- while the code that produced them is unchanged. Otherwise disk wins.
      if old.outputs_unsaved and old.source == cell.source then
        cell.outputs = old.outputs
        cell.execution_count = old.execution_count
        cell.execution_duration_ms = old.execution_duration_ms
        cell.outputs_unsaved = true
        cell._stream_state = old._stream_state
      end
    end
  end

  state.cells = cells
  state.metadata = metadata
  state.cell_ids = cell_ids

  local language = metadata.language_info and metadata.language_info.name or 'python'
  vim.b[state.facade_buf].ipynb_language = language
  if language ~= state.shadow_lang then
    local shadow = require('ipynb.lsp.shadow')
    shadow.remove(state)
    shadow.create_shadow(state)
  end

  -- :edit! unloads the buffer first, which detaches its highlighter.
  if not vim.treesitter.highlighter.active[state.facade_buf] then
    vim.treesitter.start(state.facade_buf, 'ipynb')
  end
  -- Like opening, reloading starts a fresh undo history: undo only restores
  -- text, so undoing past a reload would bring back the old cells without
  -- their outputs and metadata.
  local undolevels = vim.bo[state.facade_buf].undolevels
  vim.bo[state.facade_buf].undolevels = -1
  require('ipynb.facade').refresh(state)
  vim.bo[state.facade_buf].undolevels = undolevels
end

---Open a notebook file (or create new if doesn't exist)
---@param buf number Buffer to populate
---@param path string Path to .ipynb file
function M.open_notebook(buf, path)
  local cells, metadata, cell_ids, generated_ids
  local disk_hash

  -- Check if file exists
  if vim.fn.filereadable(path) == 1 then
    -- Read existing notebook
    local contents = table.concat(vim.fn.readfile(path, 'b'), '\n')
    cells, metadata, cell_ids, generated_ids = M.read_ipynb(path, contents)
    disk_hash = vim.fn.sha256(contents)
  else
    -- Create new empty notebook
    cells, metadata, cell_ids = M.create_empty_notebook()
    generated_ids = vim.deepcopy(cell_ids)
    vim.notify('New notebook: ' .. vim.fn.fnamemodify(path, ':t'), vim.log.levels.INFO)
  end

  -- BufReadCmd re-fires on an open notebook when it is reloaded from disk
  -- (:edit!, or autoread after an external change).
  local existing = state_mod.notebooks[buf]
  if existing then
    existing.disk_hash = disk_hash
    reload_notebook(existing, cells, metadata, cell_ids, generated_ids)
    return
  end

  -- Create state
  local state = state_mod.create(path)
  state.disk_hash = disk_hash
  state.cells = cells
  state.metadata = metadata
  state.cell_ids = cell_ids

  -- Create facade buffer
  local facade = require('ipynb.facade')
  facade.create(state, buf)

  -- Register state
  state_mod.register(state)

  -- Setup cells and visuals
  local cells_mod = require('ipynb.cells')
  cells_mod.place_markers(state)

  local visuals = require('ipynb.visuals')
  visuals.render_all(state)

  -- Setup active cell tracking (throttled, once per buffer)
  visuals.setup_active_tracking(state)

  -- Render existing outputs (including images)
  local output = require('ipynb.output')
  output.render_all(state)

  -- Setup keymaps
  local keymaps = require('ipynb.keymaps')
  keymaps.setup_facade_keymaps(state)

  -- Setup buffer-local commands
  local commands = require('ipynb.commands')
  commands.setup_buffer(state)
end

---Save a notebook file
---@param buf number Buffer number
---@param path string|nil Path to save to (defaults to source_path)
function M.save_notebook(buf, path)
  local state = state_mod.get(buf)
  if not state then
    vim.notify('No notebook state found for buffer', vim.log.levels.ERROR)
    return
  end

  path = path or state.source_path

  local source_file = vim.fn.fnamemodify(path, ':p') == vim.fn.fnamemodify(state.source_path, ':p')
  if source_file and vim.v.cmdbang == 0 then
    local current = vim.fn.filereadable(path) == 1
      and vim.fn.sha256(table.concat(vim.fn.readfile(path, 'b'), '\n')) or nil
    if current ~= state.disk_hash then
      error('Notebook changed on disk. Reload it or use :write! to overwrite.')
    end
  end

  -- Sync cells from facade buffer
  local cells_mod = require('ipynb.cells')
  cells_mod.sync_cells_from_facade(state)
  cells_mod.place_markers(state)  -- Refresh extmarks after sync

  -- Write to file
  local hash = M.write_ipynb(path, state.cells, state.metadata)
  if source_file then state.disk_hash = hash end

  -- Mark buffer as saved
  vim.bo[buf].modified = false
  for _, cell in ipairs(state.cells) do
    cell.outputs_unsaved = nil
  end

  vim.notify('Saved notebook: ' .. path, vim.log.levels.INFO)
end

---Simple JSON pretty printer
---@param json_str string
---@return string
function M.pretty_json(json_str)
  local indent = 0
  local result = {}
  local in_string = false
  local escape_next = false

  for i = 1, #json_str do
    local char = json_str:sub(i, i)

    if escape_next then
      table.insert(result, char)
      escape_next = false
    elseif char == '\\' and in_string then
      table.insert(result, char)
      escape_next = true
    elseif char == '"' then
      table.insert(result, char)
      in_string = not in_string
    elseif not in_string then
      if char == '{' or char == '[' then
        indent = indent + 1
        table.insert(result, char)
        table.insert(result, '\n')
        table.insert(result, string.rep(' ', indent * 2))
      elseif char == '}' or char == ']' then
        indent = indent - 1
        table.insert(result, '\n')
        table.insert(result, string.rep(' ', indent * 2))
        table.insert(result, char)
      elseif char == ',' then
        table.insert(result, char)
        table.insert(result, '\n')
        table.insert(result, string.rep(' ', indent * 2))
      elseif char == ':' then
        table.insert(result, char)
        table.insert(result, ' ')
      elseif char ~= ' ' and char ~= '\n' and char ~= '\t' then
        table.insert(result, char)
      end
    else
      table.insert(result, char)
    end
  end

  return table.concat(result)
end

return M
