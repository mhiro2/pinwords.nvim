---Draws pinned words, the cursor word and flashes through one decoration
---provider.
---
---Highlights are ephemeral extmarks computed while a window is redrawn, and
---only for the byte range Neovim is drawing: a long line contributes the part
---around what is on screen instead of being scanned to its end, as matchadd()
---would. Nothing is stored per window, so pinning, clearing and opening
---windows only ask for a redraw.

local pattern = require("pinwords.pattern")
local state = require("pinwords.state")

local M = {}

local NS = vim.api.nvim_create_namespace("pinwords")

-- Above treesitter (100), semantic tokens (125), diagnostics (150) and LSP
-- reference highlights (200); a pinned word outranks the cursor word.
M.PIN_PRIORITY = 210
M.CWORD_PRIORITY = 205

---@class PinwordsHighlight
---@field group string
---@field pattern string
---@field priority integer
---@field raw? string pinned text; text spanning lines is matched line by line

---@class PinwordsCompiled
---@field regex? vim.regex  pattern matched within one line
---@field parts? vim.regex[] one regex per line of a pinned text spanning lines
---@field margin integer     bytes searched beyond the drawn range

---@class PinwordsDrawEntry
---@field compiled PinwordsCompiled
---@field group string
---@field priority integer

---@type table<integer, PinwordsHighlight>
local flashes = {}

-- Compiled regexes keyed by pattern. The cursor word adds a pattern per word
-- visited, so the cache is dropped whenever it grows past this size.
local MAX_COMPILED = 256

---@type table<string, PinwordsCompiled|false>
local compiled = {}
local compiled_count = 0

---@class PinwordsFrame
---@field entries PinwordsDrawEntry[]
---@field foreign_keywords boolean the buffer's 'iskeyword' differs from the current buffer's
---@field eol string           text of an end-of-line cell: the 'listchars' eol glyph or a space
---@field cache PinwordsLineCache
---@field margin integer      bytes searched beyond a range cut inside a line
---@field probe? vim.regex    any single-line regex, to test a line's length

---What to draw in each window during the current redraw.
---@type table<integer, PinwordsFrame>
local frame = {}

---@class PinwordsLineCache
---@field key string                 changedtick and 'iskeyword' the matches hold for
---@field size integer               cached match lists
---@field rows table<integer, table<PinwordsCompiled, integer[]>>

-- Whole-line matches per buffer, so redraws that do not touch a line (moving
-- the cursor, scrolling back) skip matching it again. Dropped when the buffer
-- changes or the cache grows past this many match lists.
local MAX_CACHED_LISTS = 20000

---@type table<integer, PinwordsLineCache>
local line_caches = {}

local provider_set = false

---@param msg string
local function warn(msg)
  vim.notify("pinwords: " .. msg, vim.log.levels.WARN)
end

---@param text string
---@return vim.regex|nil
local function new_regex(text)
  local ok, regex = pcall(vim.regex, text)
  if not ok then
    warn(("invalid pattern %s: %s"):format(text, tostring(regex)))
    return nil
  end
  return regex
end

---Pinned text spanning lines becomes one anchored regex per line: the first
---must end its line, the middle ones fill a whole line and the last starts
---one, which is how Vim matches a `\n` inside a pattern.
---@param item PinwordsHighlight
---@return PinwordsCompiled|nil
local function compile_lines(item)
  local spec = pattern.parse(item.raw, item.pattern)
  if not spec then
    return nil
  end

  local prefix = spec.case_sensitive and "\\V\\C" or "\\V\\c"
  local texts = vim.split(item.raw, "\n", { plain = true })
  local parts = {}
  for i, text in ipairs(texts) do
    local head = i > 1 and "\\^" or (spec.left and "\\<" or "")
    local tail = i < #texts and "\\$" or (spec.right and "\\>" or "")
    local regex = new_regex(prefix .. head .. pattern.escape(text) .. tail)
    if not regex then
      return nil
    end
    parts[i] = regex
  end
  return { parts = parts, margin = 0 }
end

---@param item PinwordsHighlight
---@return PinwordsCompiled|nil
local function compile(item)
  local spans_lines = item.raw ~= nil and item.raw:find("\n", 1, true) ~= nil
  local key = spans_lines and (item.pattern .. "\0" .. item.raw) or item.pattern
  local entry = compiled[key]
  if entry == nil then
    if spans_lines then
      entry = compile_lines(item) or false
    else
      local regex = new_regex(item.pattern)
      -- Room for a match crossing the edge of the drawn range plus its word
      -- boundary. A literal's match is at most a couple of bytes longer than
      -- the pattern: Vim folds only a final "k" onto the 3-byte KELVIN SIGN.
      entry = regex and { regex = regex, margin = #item.pattern + 8 } or false
    end
    if compiled_count >= MAX_COMPILED then
      compiled = {}
      compiled_count = 0
    end
    compiled[key] = entry
    compiled_count = compiled_count + 1
  end
  return entry or nil
end

---Everything highlighted in `win`: pinned slots in slot order, then the cursor
---word and the flash when the window has them.
---@param win integer
---@return PinwordsHighlight[]
function M.active_matches(win)
  local items = {}

  local slots = state.get_slots()
  local numbers = vim.tbl_keys(slots)
  table.sort(numbers)
  for _, slot in ipairs(numbers) do
    local entry = slots[slot]
    if type(entry.pattern) == "string" and entry.pattern ~= "" then
      items[#items + 1] = {
        group = entry.hl_group,
        pattern = entry.pattern,
        raw = entry.raw,
        priority = M.PIN_PRIORITY,
      }
    end
  end

  local win_state = state.find_win_state(win)
  local cword = win_state and win_state.cword
  if cword and cword.enabled and type(cword.pattern) == "string" then
    items[#items + 1] = { group = "PinWordCword", pattern = cword.pattern, priority = M.CWORD_PRIORITY }
  end

  if flashes[win] then
    items[#items + 1] = flashes[win]
  end
  return items
end

---Highlight the end-of-line cell, which a match running into the next line
---covers as matchadd() shows it.
---@param buf integer
---@param row integer
---@param col integer end of the line
---@param entry PinwordsDrawEntry
---@param text string what the window shows in that cell
local function mark_eol(buf, row, col, entry, text)
  vim.api.nvim_buf_set_extmark(buf, NS, row, col, {
    virt_text = { { text, entry.group } },
    virt_text_pos = "overlay",
    priority = entry.priority,
    ephemeral = true,
  })
end

---@param buf integer
---@param row integer
---@param col integer
---@param end_col integer
---@param entry PinwordsDrawEntry
local function mark(buf, row, col, end_col, entry)
  if end_col <= col then
    return
  end
  vim.api.nvim_buf_set_extmark(buf, NS, row, col, {
    end_col = end_col,
    hl_group = entry.group,
    priority = entry.priority,
    ephemeral = true,
  })
end

---Start and end columns, flattened, of the matches of `regex` in bytes
---[from, to) of `row` (`to` nil: up to the end of the line). A cut edge hides
---the text around it from `\<`/`\>`, so a match touching an edge cut inside
---the line is dropped; the margins keep such matches off screen.
---@param regex vim.regex
---@param buf integer
---@param row integer
---@param from integer
---@param to integer|nil
---@return integer[]
local function find_matches(regex, buf, row, from, to)
  local found = {}
  local col = from
  while not to or col < to do
    local s, e
    if to then
      s, e = regex:match_line(buf, row, col, to)
    else
      s, e = regex:match_line(buf, row, col)
    end
    if not s then
      break
    end
    s, e = col + s, col + e
    if e <= s then
      break
    end
    if not ((s == from and from > 0) or (to and e == to)) then
      found[#found + 1] = s
      found[#found + 1] = e
    end
    col = e
  end
  return found
end

---@param buf integer
---@param row integer
---@param from integer
---@param to integer|nil
---@param entry PinwordsDrawEntry
---@param cache PinwordsLineCache
local function draw_single(buf, row, from, to, entry, cache)
  local found
  if from == 0 and not to then
    local row_cache = cache.rows[row]
    if not row_cache then
      row_cache = {}
      cache.rows[row] = row_cache
    end
    found = row_cache[entry.compiled]
    if not found then
      found = find_matches(entry.compiled.regex, buf, row, 0, nil)
      row_cache[entry.compiled] = found
      cache.size = cache.size + 1
    end
  else
    found = find_matches(entry.compiled.regex, buf, row, from, to)
  end

  for i = 1, #found, 2 do
    mark(buf, row, found[i], found[i + 1], entry)
  end
end

---@param buf integer
---@return PinwordsLineCache
local function line_cache_for(buf)
  local key = vim.api.nvim_buf_get_changedtick(buf) .. ":" .. vim.bo[buf].iskeyword
  local cache = line_caches[buf]
  if not cache or cache.key ~= key or cache.size > MAX_CACHED_LISTS then
    cache = { key = key, size = 0, rows = {} }
    line_caches[buf] = cache
  end
  return cache
end

---Columns, per covered line, of the match of a pinned text spanning lines
---that starts on line `first`, or false. Cached with the whole-line matches,
---so each start line is matched once per buffer change.
---@param buf integer
---@param first integer
---@param line_count integer
---@param spanning PinwordsCompiled
---@param cache PinwordsLineCache
---@return integer[][]|false
local function lines_match_at(buf, first, line_count, spanning, cache)
  local row_cache = cache.rows[first]
  if not row_cache then
    row_cache = {}
    cache.rows[first] = row_cache
  end
  local found = row_cache[spanning]
  if found ~= nil then
    return found
  end

  local parts = spanning.parts
  found = false
  if first + #parts <= line_count then
    local spans = {}
    for i, regex in ipairs(parts) do
      local s, e = regex:match_line(buf, first + i - 1)
      if not s then
        spans = nil
        break
      end
      spans[i] = { s, e }
    end
    found = spans or false
  end
  row_cache[spanning] = found
  cache.size = cache.size + 1
  return found
end

---Highlight the part on `row` of every match of a pinned text spanning lines
---that starts on `row` or the lines above it.
---@param buf integer
---@param row integer
---@param line_count integer
---@param entry PinwordsDrawEntry
---@param current PinwordsFrame
local function draw_lines(buf, row, line_count, entry, current)
  local parts = entry.compiled.parts
  for first = math.max(0, row - #parts + 1), row do
    local spans = lines_match_at(buf, first, line_count, entry.compiled, current.cache)
    if spans then
      local index = row - first + 1
      local span = spans[index]
      mark(buf, row, span[1], span[2], entry)
      if index < #parts then
        mark_eol(buf, row, span[2], entry, current.eol)
      end
    end
  end
end

---@param win integer
---@param buf integer
---@return boolean|nil
local function on_win(_, win, buf)
  local entries = {}
  local margin = 0
  local probe
  for _, item in ipairs(M.active_matches(win)) do
    local entry = compile(item)
    if entry then
      entries[#entries + 1] = { compiled = entry, group = item.group, priority = item.priority }
      if entry.regex then
        margin = math.max(margin, entry.margin)
        probe = probe or entry.regex
      end
    end
  end
  if #entries == 0 or not vim.api.nvim_buf_is_loaded(buf) then
    frame[win] = nil
    return false
  end
  -- Regexes take `\<`/`\>` from the current buffer's 'iskeyword', even when
  -- matching a line of another buffer.
  local current_buf = vim.api.nvim_get_current_buf()
  local eol = " "
  if vim.wo[win].list then
    eol = vim.wo[win].listchars:match("eol:([^,]+)") or eol
  end
  frame[win] = {
    eol = eol,
    entries = entries,
    cache = line_cache_for(buf),
    margin = margin,
    probe = probe,
    foreign_keywords = buf ~= current_buf and vim.bo[buf].iskeyword ~= vim.bo[current_buf].iskeyword,
  }
end

---@param current PinwordsFrame
---@param buf integer
---@param begin_row integer
---@param begin_col integer
---@param end_row integer
---@param end_col integer
local function draw_range(current, buf, begin_row, begin_col, end_row, end_col)
  local margin, probe = current.margin, current.probe
  local line_count = vim.api.nvim_buf_line_count(buf)

  -- An end of (row, 0) only includes the line break before it.
  local last_row = end_col == 0 and end_row - 1 or end_row
  for row = begin_row, math.min(last_row, line_count - 1) do
    local from, to = 0, nil
    if row == begin_row and begin_col > 0 then
      from = math.max(0, begin_col - margin)
    end
    if row == end_row and end_col > 0 then
      to = end_col + margin
      -- match_line() rejects an end past the line, and a line ending within
      -- the margin is searched to its end anyway.
      if probe and not pcall(probe.match_line, probe, buf, row, to, to) then
        to = nil
      end
    end

    for _, entry in ipairs(current.entries) do
      if entry.compiled.regex then
        draw_single(buf, row, from, to, entry, current.cache)
      else
        draw_lines(buf, row, line_count, entry, current)
      end
    end
  end
end

---@param win integer
---@param buf integer
---@param begin_row integer
---@param begin_col integer
---@param end_row integer
---@param end_col integer
local function on_range(_, win, buf, begin_row, begin_col, end_row, end_col)
  local current = frame[win]
  if not current then
    return
  end
  if current.foreign_keywords then
    vim.api.nvim_buf_call(buf, function()
      draw_range(current, buf, begin_row, begin_col, end_row, end_col)
    end)
  else
    draw_range(current, buf, begin_row, begin_col, end_row, end_col)
  end
end

---Register the decoration provider. Safe to call more than once.
---@return nil
function M.setup()
  if provider_set then
    return
  end
  vim.api.nvim_set_decoration_provider(NS, { on_win = on_win, on_range = on_range })
  provider_set = true
end

---Redraw every window after the pinned slots changed.
---@return nil
function M.refresh()
  vim.api.nvim__redraw({ valid = false, flush = false })
end

---Redraw one window after its cursor word or flash changed.
---@param win integer
---@return nil
function M.refresh_window(win)
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim__redraw({ win = win, valid = false, flush = false })
  end
end

---@param win integer
---@param item PinwordsHighlight
---@return nil
function M.set_flash(win, item)
  flashes[win] = item
  M.refresh_window(win)
end

---@param win integer
---@return nil
function M.clear_flash(win)
  if flashes[win] then
    flashes[win] = nil
    M.refresh_window(win)
  end
end

---Forget cached matches of a buffer that went away.
---@param buf integer
---@return nil
function M.forget_buffer(buf)
  line_caches[buf] = nil
end

---Forget per-window highlight data for a closed window.
---@param win integer
---@return nil
function M.forget_window(win)
  flashes[win] = nil
  frame[win] = nil
end

---@return nil
function M.teardown()
  flashes = {}
  frame = {}
  line_caches = {}
  compiled = {}
  compiled_count = 0
  M.refresh()
end

return M
