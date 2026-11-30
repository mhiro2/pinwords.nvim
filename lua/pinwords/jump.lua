local index = require("pinwords.jump.index")
local state = require("pinwords.state")

local M = {}

---@param slot? integer
---@return PinwordsSlot[]
local function selected_entries(slot)
  local slots = state.get_slots()

  local slot_numbers
  if slot then
    slot_numbers = { slot }
  else
    slot_numbers = vim.tbl_keys(slots)
    table.sort(slot_numbers)
  end

  local entries = {}
  for _, slot_number in ipairs(slot_numbers) do
    local entry = slots[slot_number]
    if type(entry) == "table" and type(entry.pattern) == "string" and entry.pattern ~= "" then
      entries[#entries + 1] = entry
    end
  end
  return entries
end

---@param pos table
---@return boolean
local function is_valid_pos(pos)
  return type(pos) == "table" and type(pos[1]) == "number" and type(pos[2]) == "number" and pos[1] > 0 and pos[2] > 0
end

---@param pattern string
---@param flags string
---@param stopline integer
---@return integer[]|nil
local function search_pos(pattern, flags, stopline)
  local ok, pos = pcall(vim.fn.searchpos, pattern, flags, stopline)
  if not ok or not is_valid_pos(pos) then
    return nil
  end
  return { pos[1], pos[2] }
end

---@param pos integer[]
---@param best integer[]|nil
---@param direction "forward"|"backward"
---@return integer[]|nil
local function pick_better_pos(pos, best, direction)
  if not best then
    return pos
  end

  if direction == "forward" then
    if pos[1] < best[1] or (pos[1] == best[1] and pos[2] < best[2]) then
      return pos
    end
    return best
  end

  if pos[1] > best[1] or (pos[1] == best[1] and pos[2] > best[2]) then
    return pos
  end
  return best
end

---Search every pattern from the cursor up to `stopline` and keep the nearest
---hit. Once one pattern hits, the rest only need to scan up to that line.
---@param direction "forward"|"backward"
---@param patterns string[]
---@param flags string
---@param stopline integer
---@return integer[]|nil
local function find_best_pos(direction, patterns, flags, stopline)
  local best
  for _, pattern in ipairs(patterns) do
    local pos = search_pos(pattern, flags, best and best[1] or stopline)
    if pos then
      best = pick_better_pos(pos, best, direction)
    end
  end
  return best
end

-- Lines covered by the first search window. Each later window doubles, so a
-- pattern that never matches only scans about twice as far as the nearest hit
-- of the others instead of the whole buffer.
local INITIAL_WINDOW_LINES = 128

---Scan from the cursor toward `last_line` in growing, non-overlapping windows
---and return the nearest match of the first window that has one.
---@param direction "forward"|"backward"
---@param patterns string[]
---@param flags string flags for the first window, which starts at the cursor
---@param last_line integer
---@return integer[]|nil
local function scan_toward(direction, patterns, flags, last_line)
  local forward = direction == "forward"
  local line = vim.fn.line(".")
  local size = INITIAL_WINDOW_LINES

  while true do
    local stopline = forward and math.min(line + size - 1, last_line) or math.max(line - size + 1, last_line)
    local pos = find_best_pos(direction, patterns, flags, stopline)
    if pos or stopline == last_line then
      return pos
    end

    -- Resume at the edge of the next window; "c" accepts a match right there.
    line = forward and stopline + 1 or stopline - 1
    vim.fn.cursor(line, forward and 1 or vim.v.maxcol)
    flags = forward and "nWc" or "nbWc"
    size = size * 2
  end
end

---Regex search for slots the literal index cannot match exactly. Finds the
---nearest match ahead of (or behind) the cursor, wrapping around the buffer
---edge when there is none; the wrapped scan only covers the lines between the
---opposite edge and the cursor, which the first scan never saw.
---@param direction "forward"|"backward"
---@param patterns string[]
---@return integer[]|nil pos 1-based line and 1-based column
local function regex_next_pos(direction, patterns)
  local forward = direction == "forward"
  local view = vim.fn.winsaveview()
  local cursor_line = view.lnum
  local last_line = vim.fn.line("$")

  local pos = scan_toward(direction, patterns, forward and "nW" or "nbW", forward and last_line or 1)
  if not pos then
    if forward then
      vim.fn.cursor(1, 1)
    else
      vim.fn.cursor(last_line, vim.v.maxcol)
    end
    pos = scan_toward(direction, patterns, forward and "nWc" or "nbWc", cursor_line)
  end

  -- The scans move the cursor to window edges; put it (and the view) back.
  vim.fn.winrestview(view)
  return pos
end

---@class PinwordsJumpPlan
---@field idx? PinwordsJumpIndex absent when every slot needs regex search
---@field hit_lists PinwordsJumpHits[]
---@field patterns string[] slots left to regex search

---@param entries PinwordsSlot[]
---@return PinwordsJumpPlan
local function plan(entries)
  local literal, patterns = {}, {}
  for _, entry in ipairs(entries) do
    local spec = index.literal_spec(entry)
    if spec then
      literal[#literal + 1] = { entry = entry, spec = spec }
    else
      patterns[#patterns + 1] = entry.pattern
    end
  end
  if #literal == 0 then
    return { hit_lists = {}, patterns = patterns }
  end

  local idx = index.get(vim.api.nvim_get_current_buf())
  local pinned = {}
  for _, entry in pairs(state.get_slots()) do
    pinned[index.key(entry)] = true
  end
  index.retain(idx, pinned)

  local hit_lists = {}
  for _, item in ipairs(literal) do
    local hits = index.hits(idx, item.entry, item.spec)
    if hits then
      hit_lists[#hit_lists + 1] = hits
    else
      patterns[#patterns + 1] = item.entry.pattern
    end
  end
  return { idx = idx, hit_lists = hit_lists, patterns = patterns }
end

---@param jump_plan PinwordsJumpPlan
---@param direction "forward"|"backward"
---@return integer[]|nil pos 1-based line and 0-based byte column
local function find_next_pos(jump_plan, direction)
  local forward = direction == "forward"
  local idx = jump_plan.idx
  if not idx then
    local pos = regex_next_pos(direction, jump_plan.patterns)
    return pos and { pos[1], pos[2] - 1 }
  end

  local cursor_pos = vim.api.nvim_win_get_cursor(0)
  local cursor = index.offset_of(idx, cursor_pos[1], cursor_pos[2])

  -- Distance travelled from the cursor, counting a wrap around the buffer
  -- edge; a hit at the cursor itself is reached only after a full wrap.
  local total = #idx.text + 1
  local function distance(offset)
    local d = forward and offset - cursor or cursor - offset
    return d > 0 and d or d + total
  end

  local best
  for _, hits in ipairs(jump_plan.hit_lists) do
    local offset = index.next_hit(idx, hits, cursor, forward)
    if offset and (not best or distance(offset) < distance(best)) then
      best = offset
    end
  end

  if #jump_plan.patterns > 0 then
    local pos = regex_next_pos(direction, jump_plan.patterns)
    if pos then
      local offset = index.offset_of(idx, pos[1], pos[2] - 1)
      if not best or distance(offset) < distance(best) then
        best = offset
      end
    end
  end

  if not best then
    return nil
  end
  local lnum, col = index.position_of(idx, best)
  return { lnum, col }
end

---@param direction "forward"|"backward"
---@param jump_plan PinwordsJumpPlan
---@param count integer
---@return boolean
local function do_search(direction, jump_plan, count)
  local found = false

  for _ = 1, count do
    local pos = find_next_pos(jump_plan, direction)
    if not pos then
      break
    end
    if not found then
      -- Record the jumplist entry synchronously: feeding "m'" through
      -- nvim_feedkeys with "x" would also run any pending typeahead first,
      -- so keys typed after the jump would act on the original position.
      vim.cmd("normal! m'")
    end
    vim.api.nvim_win_set_cursor(0, pos)
    found = true
  end

  return found
end

---@param direction "forward"|"backward"
---@param slot? integer
---@return boolean success
local function jump(direction, slot)
  local entries = selected_entries(slot)
  if #entries == 0 then
    index.clear()
    vim.notify("pinwords: no pinned words to jump to", vim.log.levels.INFO)
    return false
  end

  local found = do_search(direction, plan(entries), vim.v.count1)
  if not found then
    vim.notify("pinwords: no more matches", vim.log.levels.INFO)
    return false
  end

  return true
end

---@param slot? integer
---@return boolean success
function M.next(slot)
  return jump("forward", slot)
end

---@param slot? integer
---@return boolean success
function M.prev(slot)
  return jump("backward", slot)
end

---Drop the cached buffer index, e.g. once nothing is pinned.
---@return nil
function M.teardown()
  index.clear()
end

return M
