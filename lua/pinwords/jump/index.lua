---Literal match index for jumps.
---
---Pinned words are literals, so instead of running one Vim regex per slot over
---the buffer (which costs seconds on large buffers with several
---case-insensitive slots), the buffer text is joined once per changedtick and
---scanned with plain string search. Every hit is then checked against the
---rules Vim's `\<`/`\>` and case folding apply, so the positions are the ones
---`searchpos()` with the slot's pattern would find. Slots whose semantics
---cannot be reproduced exactly here are reported as unsupported and left to
---the regex search.

local pattern = require("pinwords.pattern")

local M = {}

---@class PinwordsJumpIndex
---@field buf integer
---@field tick integer
---@field iskeyword string
---@field text string            buffer lines joined and terminated by "\n"
---@field lower? string          `text` with ASCII letters lowered, built on demand
---@field line_starts integer[]  byte offset (1-based) of each line in `text`
---@field classes table<string, integer>
---@field hits table<string, PinwordsJumpHits|false>

---@class PinwordsJumpHits
---@field offsets integer[] sorted start offsets of every (overlapping) match
---@field len integer       byte length of each match
---@field chains table<integer, integer[]> per-line matches under 'cpoptions' c

---Only the most recently used buffer is indexed: jumps repeat in one buffer,
---and keeping a single copy bounds the memory held for large buffers.
---@type PinwordsJumpIndex|nil
local cache

local NEWLINE = 10

-- LuaJIT lowers ASCII only; PUC Lua's tolower() may follow the locale, so it
-- gets an explicit ASCII mapping instead.
local ascii_lower = string.lower
if not jit then
  local map = {}
  for byte = 65, 90 do
    map[string.char(byte)] = string.char(byte + 32)
  end
  ascii_lower = function(text)
    return (text:gsub("[A-Z]", map))
  end
end

-- Under `\c`, Vim folds these onto the ASCII letters `k` and `s` (KELVIN SIGN
-- and LATIN SMALL LETTER LONG S); no other non-ASCII character folds onto
-- ASCII. A buffer containing them needs the regex search for such words.
local FOLDS_TO_ASCII = { k = "\226\132\170", s = "\197\191" }

---@param buf integer
---@param tick integer
---@param iskeyword string
---@return PinwordsJumpIndex
local function build(buf, tick, iskeyword)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local line_starts = {}
  local offset = 1
  for i = 1, #lines do
    line_starts[i] = offset
    offset = offset + #lines[i] + 1
  end
  -- The trailing "\n" lets a pinned text ending in a line break match at the
  -- end of the last line, as `\n` does in Vim.
  lines[#lines + 1] = ""

  return {
    buf = buf,
    tick = tick,
    iskeyword = iskeyword,
    text = table.concat(lines, "\n"),
    line_starts = line_starts,
    classes = {},
    hits = {},
  }
end

---@param buf integer
---@return PinwordsJumpIndex
function M.get(buf)
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local iskeyword = vim.bo[buf].iskeyword
  if not (cache and cache.buf == buf and cache.tick == tick and cache.iskeyword == iskeyword) then
    cache = build(buf, tick, iskeyword)
  end
  return cache
end

---@return nil
function M.clear()
  cache = nil
end

---Byte offset in `text` of a (1-based line, 0-based byte column) position.
---@param index PinwordsJumpIndex
---@param lnum integer
---@param col integer
---@return integer
function M.offset_of(index, lnum, col)
  return index.line_starts[lnum] + col
end

---@param index PinwordsJumpIndex
---@param offset integer
---@return integer lnum, integer col 1-based line and 0-based byte column
function M.position_of(index, offset)
  local starts = index.line_starts
  local lo, hi = 1, #starts
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if starts[mid] <= offset then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return lo, offset - starts[lo]
end

---@param byte integer
---@return integer
local function utf8_length(byte)
  if byte < 0xC0 then
    return 1
  elseif byte < 0xE0 then
    return 2
  elseif byte < 0xF0 then
    return 3
  end
  return 4
end

---Character class as used by `\<`/`\>`, under the current buffer's 'iskeyword'.
---@param index PinwordsJumpIndex
---@param char string
---@return integer
local function class_of(index, char)
  local class = index.classes[char]
  if not class then
    class = vim.fn.charclass(char)
    index.classes[char] = class
  end
  return class
end

-- Whether a character composes onto the one before it; this does not depend
-- on the buffer, so it is shared by every index.
---@type table<string, boolean>
local composing_chars = {}

---@param char string
---@return boolean
local function is_composing(char)
  if char:byte() < 0x80 then
    return false
  end
  local composing = composing_chars[char]
  if composing == nil then
    -- A composing character merges into the preceding base character, so the
    -- pair counts as one character when composing characters are skipped.
    composing = vim.fn.strchars("a" .. char, 1) == 1
    composing_chars[char] = composing
  end
  return composing
end

---Character starting at byte `pos` of `text`.
---@param text string
---@param pos integer
---@return string
local function char_at(text, pos)
  return text:sub(pos, pos + utf8_length(text:byte(pos)) - 1)
end

---Start byte of the character that ends right before byte `pos`.
---@param text string
---@param pos integer
---@return integer
local function char_start_before(text, pos)
  local start = pos - 1
  while start > 1 do
    local byte = text:byte(start)
    if byte < 0x80 or byte >= 0xC0 then
      break
    end
    start = start - 1
  end
  return start
end

---Class of the base character ending right before byte `pos`, or nil at the
---start of a line. Composing characters belong to their base character, as in
---Vim's previous-class lookup; one at the start of a line has no base and
---stands for itself.
---@param index PinwordsJumpIndex
---@param text string
---@param pos integer
---@return integer|nil
local function class_before(index, text, pos)
  local char
  while pos > 1 and text:byte(pos - 1) ~= NEWLINE do
    local start = char_start_before(text, pos)
    char = text:sub(start, pos - 1)
    if not is_composing(char) then
      break
    end
    pos = start
  end
  return char and class_of(index, char) or nil
end

---Match semantics of the slot when its literal can be matched here exactly,
---as far as the pinned text alone decides; nil sends it to regex search.
---@param entry PinwordsSlot
---@return PinwordsPatternSpec|nil
function M.literal_spec(entry)
  local raw = entry.raw
  local spec = pattern.parse(raw, entry.pattern)
  if not spec or raw == "" or raw:find("\0", 1, true) then
    return nil
  end
  local first = raw:byte(1)
  if first >= 0x80 and first < 0xC0 then
    return nil
  end
  -- Vim matches a composing character in the pattern loosely (on any base
  -- character, or among extra and reordered marks), which a byte search
  -- cannot express.
  local pos = 1
  while pos <= #raw do
    local char = char_at(raw, pos)
    if is_composing(char) then
      return nil
    end
    pos = pos + #char
  end
  -- Vim folds case beyond ASCII; only ASCII words are folded the same way here.
  if not spec.case_sensitive and raw:find("[\128-\255]") then
    return nil
  end
  return spec
end

---Whether the buffer holds a character that folds onto a letter of the
---case-insensitive literal, which only the regex search matches.
---@param index PinwordsJumpIndex
---@param raw string
---@param spec PinwordsPatternSpec
---@return boolean
local function has_folding_chars(index, raw, spec)
  if spec.case_sensitive then
    return false
  end
  local folded = ascii_lower(raw)
  for letter, char in pairs(FOLDS_TO_ASCII) do
    if folded:find(letter, 1, true) and index.text:find(char, 1, true) then
      return true
    end
  end
  return false
end

---@param index PinwordsJumpIndex
---@param raw string
---@param spec PinwordsPatternSpec
---@return PinwordsJumpHits
local function collect(index, raw, spec)
  local text = index.text
  local haystack, needle = text, raw
  if not spec.case_sensitive then
    index.lower = index.lower or ascii_lower(text)
    haystack, needle = index.lower, ascii_lower(raw)
  end

  local hits = {}
  local len = #needle
  local init = 1
  while true do
    local start = haystack:find(needle, init, true)
    if not start then
      break
    end
    local after = start + len
    -- Overlapping hits count, like repeated searches from each match.
    init = start + 1

    -- A needle ending in the final "\n" stops at the end of the text, which
    -- behaves like the end of a line.
    local next_byte = text:byte(after) or NEWLINE
    -- A composing character right after the match belongs to its last
    -- character, so Vim does not match there; one starting the next line
    -- stands on its own.
    local ok = next_byte == NEWLINE or text:byte(after - 1) == NEWLINE or not is_composing(char_at(text, after))
    -- Word classes come from the matched text, not the pinned one: under `\c`
    -- an upper-case letter may fall outside 'iskeyword' while its lower-case
    -- form is inside.
    if ok and spec.left then
      local first_class = class_of(index, char_at(text, start))
      ok = first_class > 1 and class_before(index, text, start) ~= first_class
    end
    if ok and spec.right then
      local last_class = class_before(index, text, after) or 0
      local next_class = next_byte == NEWLINE and 0 or class_of(index, char_at(text, after))
      ok = last_class > 1 and next_class ~= last_class
    end
    if ok then
      hits[#hits + 1] = start
    end
  end
  return { offsets = hits, len = len, chains = {} }
end

---@param entry PinwordsSlot
---@return string
function M.key(entry)
  return entry.pattern .. "\0" .. entry.raw
end

---Drop the matches of slots that are no longer pinned.
---@param index PinwordsJumpIndex
---@param keep table<string, boolean> keys from M.key() of the pinned slots
---@return nil
function M.retain(index, keep)
  for key in pairs(index.hits) do
    if not keep[key] then
      index.hits[key] = nil
    end
  end
end

---Matches of a slot whose literal_spec() is `spec`, or nil when this buffer
---still needs the regex search for it.
---@param index PinwordsJumpIndex
---@param entry PinwordsSlot
---@param spec PinwordsPatternSpec
---@return PinwordsJumpHits|nil
function M.hits(index, entry, spec)
  local key = M.key(entry)
  local hits = index.hits[key]
  if hits == nil then
    hits = not has_folding_chars(index, entry.raw, spec) and collect(index, entry.raw, spec) or false
    index.hits[key] = hits
  end
  return hits or nil
end

---First position in sorted `list` whose value is greater than `value`
---(or at least `value` when `inclusive`).
---@param list integer[]
---@param value integer
---@param inclusive? boolean
---@return integer
local function bound(list, value, inclusive)
  local lo, hi = 1, #list + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    if list[mid] < value or (not inclusive and list[mid] == value) then
      lo = mid + 1
    else
      hi = mid
    end
  end
  return lo
end

---@param index PinwordsJumpIndex
---@param offset integer
---@return integer line_start, integer next_line_start
local function line_bounds(index, offset)
  local lnum = M.position_of(index, offset)
  return index.line_starts[lnum], index.line_starts[lnum + 1] or (#index.text + 1)
end

---Matches a search reports within one line when the 'cpoptions' flag `c`
---makes it resume at the end of each match: scanning from the line start,
---overlapping matches are skipped and the scan stops after a match that runs
---into the next line. Cached per line.
---@param hits PinwordsJumpHits
---@param line_start integer
---@param line_end integer
---@return integer[]
local function line_chain(hits, line_start, line_end)
  local chain = hits.chains[line_start]
  if chain then
    return chain
  end

  local offsets = hits.offsets
  chain = {}
  local allowed = line_start
  local i = bound(offsets, line_start, true)
  while offsets[i] and offsets[i] < line_end do
    local start = offsets[i]
    if start >= allowed then
      chain[#chain + 1] = start
      if start + hits.len >= line_end then
        break
      end
      allowed = start + hits.len
    end
    i = i + 1
  end
  hits.chains[line_start] = chain
  return chain
end

---The match `searchpos()` with the slot's pattern and the "w" flag reaches
---from the byte offset `cursor`, moving forward or backward.
---@param index PinwordsJumpIndex
---@param hits PinwordsJumpHits
---@param cursor integer
---@param forward boolean
---@return integer|nil
function M.next_hit(index, hits, cursor, forward)
  local offsets = hits.offsets
  if #offsets == 0 then
    return nil
  end

  -- Without the flag every match counts, so the nearest one in the buffer is
  -- the answer.
  if not vim.o.cpoptions:find("c", 1, true) then
    if forward then
      return offsets[bound(offsets, cursor)] or offsets[1]
    end
    return offsets[bound(offsets, cursor, true) - 1] or offsets[#offsets]
  end

  local line_start, line_end = line_bounds(index, cursor)
  local chain = line_chain(hits, line_start, line_end)

  if forward then
    -- Later lines (and the wrap to the top) report their first match.
    return chain[bound(chain, cursor)] or offsets[bound(offsets, line_end, true)] or offsets[1]
  end

  local best = chain[bound(chain, cursor, true) - 1]
  if best then
    return best
  end
  -- Earlier lines (and the wrap to the bottom) report their last match.
  local last = offsets[bound(offsets, line_start, true) - 1] or offsets[#offsets]
  local last_chain = line_chain(hits, line_bounds(index, last))
  return last_chain[#last_chain]
end

return M
