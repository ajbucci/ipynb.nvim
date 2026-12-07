-- ipynb/output.lua - Cell output rendering
-- Renders output as virtual lines (virt_lines extmarks)

local M = {}

local output_ns = vim.api.nvim_create_namespace('notebook_outputs')

---Convert Jupyter text to string (handles both string and array formats)
---@param text string|table|nil
---@return string
local function to_string(text)
  if type(text) == 'table' then
    return table.concat(text, '')
  end
  return text or ''
end

---Apply terminal-style stream controls to text.
---The cursor is a Unicode codepoint offset so progress bars using block
---characters overwrite one character at a time instead of one UTF-8 byte.
---@param text string Existing normalized text
---@param cursor number Current cursor offset (0-based)
---@param new_text string Incoming stream text
---@return string text Normalized text
---@return number cursor Updated cursor offset
local function process_stream_text(text, cursor, new_text)
  local chars = vim.fn.str2list(text, true)
  cursor = math.max(0, math.min(cursor, #chars))

  for _, char in ipairs(vim.fn.str2list(new_text, true)) do
    if char == 8 then -- \b: remove the character before the cursor
      if cursor > 0 and chars[cursor] ~= 10 then
        table.remove(chars, cursor)
        cursor = cursor - 1
      end
    elseif char == 13 then -- \r: return to the beginning of the current line
      while cursor > 0 and chars[cursor] ~= 10 do
        cursor = cursor - 1
      end
    elseif char == 10 then -- \n: finish the current logical line
      table.insert(chars, char)
      cursor = #chars
    else
      cursor = cursor + 1
      chars[cursor] = char
    end
  end

  return vim.fn.list2str(chars, true), cursor
end

---Append an output to a cell, coalescing adjacent streams of the same kind.
---Carriage returns update the current logical line, matching Jupyter frontend
---behavior for progress bars and other terminal-style stream output.
---@param cell Cell
---@param output Output
function M.append_output(cell, output)
  cell.outputs = cell.outputs or {}
  cell.outputs_unsaved = true

  if output.output_type ~= 'stream' then
    table.insert(cell.outputs, output)
    cell._stream_state = nil
    return
  end

  local previous = cell.outputs[#cell.outputs]
  local can_coalesce = previous
    and previous.output_type == 'stream'
    and previous.name == output.name

  if can_coalesce then
    local stream_state = cell._stream_state
    local cursor
    if stream_state and stream_state.output_index == #cell.outputs then
      cursor = stream_state.cursor
    else
      -- Recover sensibly for pre-existing output or transient state loss.
      local normalized
      normalized, cursor = process_stream_text('', 0, to_string(previous.text))
      previous.text = normalized
    end

    previous.text, cursor = process_stream_text(
      to_string(previous.text),
      cursor,
      to_string(output.text)
    )
    cell._stream_state = { output_index = #cell.outputs, cursor = cursor }
    return
  end

  local cursor
  output.text, cursor = process_stream_text('', 0, to_string(output.text))
  table.insert(cell.outputs, output)
  cell._stream_state = { output_index = #cell.outputs, cursor = cursor }
end

---Helper to add text/plain data as virtual lines (handles string or table)
---@param lines table[] Virtual lines array to append to
---@param text_plain string|table The text/plain data
---@param prefix string|nil Optional prefix for first line (e.g., "Out: ")
---@param hl string|nil Highlight group
local function add_text_plain_lines(lines, text_plain, prefix, hl)
  local text = to_string(text_plain)

  -- Remove single trailing newline (output formatting), but preserve intentional blank lines
  if text:sub(-1) == '\n' then
    text = text:sub(1, -2)
  end

  -- Split by newlines
  local text_lines = vim.split(text, '\n', { plain = true })

  for i, line in ipairs(text_lines) do
    if i == 1 and prefix then
      table.insert(lines, { { prefix .. line, hl } })
    else
      table.insert(lines, { { line, hl } })
    end
  end
end

---Render a single output item as virtual line specs
---@param output table Output object
---@return table[] Virtual line specs
function M.render_output(output)
  local lines = {}
  local images_mod = require('ipynb.images')

  if output.output_type == 'stream' then
    add_text_plain_lines(lines, output.text, nil, 'IpynbOutput')
  elseif output.output_type == 'execute_result' then
    -- Check if this has image data
    local has_image = images_mod.get_image_data(output)

    if has_image then
      -- Image will be rendered by snacks.nvim if available, skip text here to avoid extmark conflict
      if not images_mod.is_available() then
        table.insert(lines, { { '[Image output - install snacks.nvim to view]', 'Comment' } })
      end
    else
      if output.data and output.data['text/plain'] then
        add_text_plain_lines(lines, output.data['text/plain'], 'Out: ', 'IpynbOutput')
      else
        table.insert(lines, { { 'Out: ' .. vim.inspect(output.data), 'IpynbOutput' } })
      end
    end
  elseif output.output_type == 'error' then
    local msg = (output.ename or 'Error') .. ': ' .. (output.evalue or 'Unknown error')
    table.insert(lines, { { msg, 'IpynbOutputError' } })
    -- Include traceback if available
    if output.traceback then
      for _, tb_line in ipairs(output.traceback) do
        -- Strip ANSI codes from traceback
        local clean = tb_line:gsub('\027%[[%d;]*m', '')
        table.insert(lines, { { clean, 'IpynbOutputError' } })
      end
    end
  elseif output.output_type == 'display_data' then
    -- Check if this has image data
    local has_image = images_mod.get_image_data(output)

    if has_image then
      -- Image will be rendered inline if snacks.nvim available
      if images_mod.is_available() then
        -- Show text/plain as caption above image (split by newlines)
        if output.data and output.data['text/plain'] then
          add_text_plain_lines(lines, output.data['text/plain'], nil, 'IpynbOutput')
        end
      else
        table.insert(lines, { { '[Image output - install snacks.nvim to view]', 'Comment' } })
      end
    else
      if output.data and output.data['text/plain'] then
        add_text_plain_lines(lines, output.data['text/plain'], nil, 'IpynbOutput')
      else
        table.insert(lines, { { '[Display]', 'IpynbOutput' } })
      end
    end
  end

  return lines
end

---Build plain text lines from cell outputs (for float buffer)
---@param cell table Cell with outputs
---@return string[] lines Plain text lines
function M.build_output_text(cell)
  local lines = {}
  local images_mod = require('ipynb.images')

  if not cell.outputs or #cell.outputs == 0 then
    return lines
  end

  for _, output in ipairs(cell.outputs) do
    if output.output_type == 'stream' then
      local text = to_string(output.text)

      -- Match display behavior: trim one trailing newline but keep intentional blank lines
      if text:sub(-1) == '\n' then
        text = text:sub(1, -2)
      end

      for _, line in ipairs(vim.split(text, '\n', { plain = true })) do
        table.insert(lines, line)
      end
    elseif output.output_type == 'execute_result' then
      local has_image = images_mod.get_image_data(output)
      if has_image and not images_mod.is_available() then
        table.insert(lines, '[Image output - install snacks.nvim to view]')
      elseif output.data and output.data['text/plain'] then
        local text = to_string(output.data['text/plain'])
        for i, line in ipairs(vim.split(text, '\n', { plain = true })) do
          if i == 1 then
            table.insert(lines, 'Out: ' .. line)
          else
            table.insert(lines, line)
          end
        end
      else
        local inspected = vim.inspect(output.data)
        for i, line in ipairs(vim.split(inspected, '\n', { plain = true })) do
          if i == 1 then
            table.insert(lines, 'Out: ' .. line)
          else
            table.insert(lines, line)
          end
        end
      end
    elseif output.output_type == 'error' then
      local ename = output.ename or 'Error'
      local evalue = output.evalue or 'Unknown error'
      -- Split error message by newlines
      for i, line in ipairs(vim.split(evalue, '\n', { plain = true })) do
        if i == 1 then
          table.insert(lines, ename .. ': ' .. line)
        else
          table.insert(lines, line)
        end
      end
      if output.traceback then
        for _, tb_line in ipairs(output.traceback) do
          local clean = tb_line:gsub('\027%[[%d;]*m', '')
          -- Traceback lines might also contain newlines
          for _, l in ipairs(vim.split(clean, '\n', { plain = true })) do
            table.insert(lines, l)
          end
        end
      end
    elseif output.output_type == 'display_data' then
      local has_image = images_mod.get_image_data(output)
      if has_image and not images_mod.is_available() then
        table.insert(lines, '[Image output - install snacks.nvim to view]')
      elseif output.data and output.data['text/plain'] then
        local text = to_string(output.data['text/plain'])
        for _, line in ipairs(vim.split(text, '\n', { plain = true })) do
          table.insert(lines, line)
        end
      else
        table.insert(lines, '[Display]')
      end
    end
  end

  return lines
end

---Render outputs for a cell as virtual lines with true text/image interleaving
---All outputs (text and images) are combined into a single extmark's virt_lines
---This guarantees correct ordering: text1 → img1 → text2 → img2 → etc.
---@param state NotebookState
---@param cell_idx number
---@param skip_image_render boolean|nil Unused, kept for API compatibility
function M.render_outputs(state, cell_idx, skip_image_render)
  if not vim.api.nvim_buf_is_loaded(state.facade_buf) then return end
  local cell = state.cells[cell_idx]
  if not cell.outputs or #cell.outputs == 0 then
    return
  end

  local cells_mod = require('ipynb.cells')
  local images_mod = require('ipynb.images')
  local _, end_line = cells_mod.get_cell_range(state, cell_idx)

  -- Clear old extmark for this cell
  if cell.output_extmark then
    pcall(vim.api.nvim_buf_del_extmark, state.facade_buf, output_ns, cell.output_extmark)
    cell.output_extmark = nil
  end

  -- Clear existing images
  if cell.id then
    images_mod.clear_images(state, cell.id)
  end

  -- Build all virt_lines in order with true interleaving
  local virt_lines = {}
  local image_index = 0

  -- Output separator
  table.insert(virt_lines, { { '┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄', 'IpynbBorder' } })

  for _, output in ipairs(cell.outputs) do
    local has_image = images_mod.get_image_data(output)

    if has_image and images_mod.supports_placeholders() then
      -- Get image placeholder lines for true interleaving
      image_index = image_index + 1
      local img_lines, _ = images_mod.get_image_virt_lines(state, cell, output, image_index)
      if img_lines then
        for _, line in ipairs(img_lines) do
          table.insert(virt_lines, line)
        end
      else
        -- Fallback if image loading failed
        table.insert(virt_lines, { { '[Image failed to load]', 'Comment' } })
      end
    elseif has_image and images_mod.is_available() then
      -- Terminal doesn't support placeholders, show placeholder text
      table.insert(virt_lines, { { '[Image - placeholders not supported]', 'Comment' } })
    else
      -- Add text lines to virt_lines array
      local rendered = M.render_output(output)
      for _, line in ipairs(rendered) do
        table.insert(virt_lines, line)
      end
    end
  end

  -- Create single extmark with all virt_lines (text + images interleaved)
  -- Order is guaranteed by array order
  if #virt_lines > 0 then
    cell.output_extmark = vim.api.nvim_buf_set_extmark(state.facade_buf, output_ns, end_line, 0, {
      virt_lines = virt_lines,
      undo_restore = false,
      strict = false,
    })
    require('ipynb.edit').refresh_after_output(state, cell_idx)
  end
end

---Clear outputs for a cell
---@param state NotebookState
---@param cell_idx number
function M.clear_outputs(state, cell_idx)
  local cell = state.cells[cell_idx]
  if not cell then
    return
  end

  local images_mod = require('ipynb.images')

  -- Clear images first (using cell.id)
  if cell.id then
    images_mod.clear_images(state, cell.id)
  end

  -- Clear output extmark
  if cell.output_extmark then
    pcall(vim.api.nvim_buf_del_extmark, state.facade_buf, output_ns, cell.output_extmark)
    cell.output_extmark = nil
    require('ipynb.edit').refresh_after_output(state, cell_idx)
  end

  cell.outputs = {}
  cell._stream_state = nil
  cell.outputs_unsaved = true
end

---Clear all outputs
---@param state NotebookState
function M.clear_all_outputs(state)
  local images_mod = require('ipynb.images')

  -- Clear all images first
  images_mod.clear_all_images(state)

  for i, _ in ipairs(state.cells) do
    M.clear_outputs(state, i)
  end
end

---Render all cell outputs
---@param state NotebookState
function M.render_all(state)
  vim.api.nvim_buf_clear_namespace(state.facade_buf, output_ns, 0, -1)
  -- Render each cell's outputs fully (including images) before moving to next cell
  -- This maintains correct text/image interleaving within each cell
  for i, cell in ipairs(state.cells) do
    if cell.type == 'code' and cell.outputs and #cell.outputs > 0 then
      M.render_outputs(state, i, false)  -- render images synchronously
    end
  end
end

---Get the rows a cell's outputs render as in the notebook, without the
---separator above them. Image rows hold placeholders for placements that
---already exist, so they show the same images wherever they are drawn.
---@param state NotebookState
---@param cell table Cell object
---@return table[] rows Each a list of { text, hl_group } chunks
local function get_output_rows(state, cell)
  if not cell.output_extmark then
    return {}
  end
  local ok, mark = pcall(vim.api.nvim_buf_get_extmark_by_id, state.facade_buf, output_ns, cell.output_extmark, {
    details = true,
  })
  local rows = ok and mark[3] and mark[3].virt_lines or {}
  local first = rows[1] and rows[1][1]
  if first and first[2] == 'IpynbBorder' then
    rows = vim.list_slice(rows, 2)
  end
  return rows
end

---Write output rows into a buffer, one line per row, keeping their highlights
---@param buf number
---@param rows table[] Rows from get_output_rows
---@return boolean has_images Whether any row is an image placeholder
local function set_rows(buf, rows)
  local lines, marks = { '' }, {}
  local has_images = false
  for row, chunks in ipairs(rows) do
    if row > 1 then lines[#lines + 1] = '' end
    for _, chunk in ipairs(chunks) do
      local groups = type(chunk[2]) == 'table' and chunk[2] or { chunk[2] }
      for index, text in ipairs(vim.split(chunk[1], '\n', { plain = true })) do
        if index > 1 then lines[#lines + 1] = '' end
        local col = #lines[#lines]
        lines[#lines] = lines[#lines] .. text
        for _, group in ipairs(groups) do
          marks[#marks + 1] = { #lines - 1, col, col + #text, group }
          if group:match('^IpynbImage') then has_images = true end
        end
      end
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, output_ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  return has_images
end

---Open cell output in a floating buffer for copying/inspection
---@param state NotebookState
---@param cell_idx number|nil Cell index (nil = current cell)
function M.open_output_float(state, cell_idx)
  local cells_mod = require('ipynb.cells')

  -- Get current cell if not specified
  if not cell_idx then
    local cursor_line = vim.api.nvim_win_get_cursor(0)[1] - 1
    cell_idx = cells_mod.get_cell_at_line(state, cursor_line)
  end

  if not cell_idx then
    vim.notify('No cell at cursor', vim.log.levels.WARN)
    return
  end

  local cell = state.cells[cell_idx]
  if not cell then
    vim.notify('Cell not found', vim.log.levels.WARN)
    return
  end

  if not cell.outputs or #cell.outputs == 0 then
    vim.notify('No output for this cell', vim.log.levels.INFO)
    return
  end

  -- Plain text output, for yanking
  local lines = M.build_output_text(cell)

  -- The float shows the rendered rows (text and images) as real lines, so
  -- the cursor can step through output taller than a window: as virtual
  -- lines in the notebook, Neovim skips such output whole when scrolling.
  local rows = get_output_rows(state, cell)
  if #rows == 0 and #lines == 0 then
    vim.notify('No text output for this cell', vim.log.levels.INFO)
    return
  end

  -- Create buffer for output
  local buf = vim.api.nvim_create_buf(false, true)
  local has_images = false
  if #rows > 0 then
    has_images = set_rows(buf, rows)
  else
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  end
  local shown = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

  -- Buffer settings
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = 'notebook_output'

  -- Calculate float dimensions
  local width = math.min(100, math.floor(vim.o.columns * 0.8))
  -- Images are sized to the notebook window, so give them most of the screen
  local height = math.min(#shown + 2, math.floor(vim.o.lines * (has_images and 0.9 or 0.7)))

  -- Find max line width for better sizing
  local max_line_width = 0
  for _, line in ipairs(shown) do
    max_line_width = math.max(max_line_width, vim.fn.strdisplaywidth(line))
  end
  width = math.min(math.max(width, max_line_width + 4), vim.o.columns - 4)

  -- Center the float
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  -- Open float window
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    row = row,
    col = col,
    width = width,
    height = height,
    style = 'minimal',
    border = 'rounded',
    title = ' Cell Output [' .. cell_idx .. '] ',
    title_pos = 'center',
  })

  -- Window settings
  -- A wrapped placeholder row would split its image across two rows
  vim.wo[win].wrap = not has_images
  vim.wo[win].cursorline = true
  vim.wo[win].number = true

  -- Keymaps for the output float
  local close = function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  local opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set('n', 'q', close, opts)
  vim.keymap.set('n', '<Esc>', close, opts)
  vim.keymap.set('n', '<C-c>', close, opts)

  -- Yank all output
  vim.keymap.set('n', 'Y', function()
    local all_text = table.concat(lines, '\n')
    vim.fn.setreg('+', all_text)
    vim.fn.setreg('"', all_text)
    vim.notify('Output copied to clipboard', vim.log.levels.INFO)
  end, vim.tbl_extend('force', opts, { desc = 'Yank all output' }))
end

return M
