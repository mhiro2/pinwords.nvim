---Literal match index for jumps.
---
---Pinned words are literals, so instead of running one Vim regex per slot over
---the buffer (which costs seconds on large buffers with several
---case-insensitive slots), the buffer is split into chunks of lines whose joined
---text is scanned with plain string search. Every hit is then checked against
---the rules Vim's `\<`/`\>` and case folding apply, so the positions are the
---ones `searchpos()` with the slot's pattern would find. Slots whose semantics
---cannot be reproduced exactly here are left to the regex search.
---
---A jump visits chunks outward from the cursor and reads only the ones it
---needs; an edit drops only the chunks it touches.

local pattern = require("pinwords.pattern")

local M = {}

---@class PinwordsJumpIndex
---@field buf integer
---@field tick integer|nil      changedtick the chunks hold for, nil once stale
---@field iskeyword string
---@field line_count integer
---@field breaks integer        most line breaks in a literal searched so far
---@field chunks PinwordsJumpChunk[] consecutive, covering the whole buffer
---@field classes table<string, integer>
---@field keys table<string, boolean> keys that may have matches in some chunk

---@class PinwordsJumpChunk
---@field first integer         1-based first line
---@field count integer         number of lines
---@field text? string          lines each terminated by "\n", read on demand
---@field lower? string         `text` with ASCII letters lowered, built on demand
---@field line_starts integer[] byte offset (1-based) of each line in `text`
---@field holds table<string, boolean> whether `text` holds a character
---@field hits table<string, PinwordsJumpHits|false> false: needs regex search

---@class PinwordsJumpHits
---@field offsets integer[] sorted start offsets of every (overlapping) match
---@field len integer       byte length of each match
---@field chains table<integer, integer[]> per-line matches under 'cpoptions' c

---A pinned slot whose literal the index can match.
---@class PinwordsJumpLiteral
---@field key string
---@field raw string
---@field pattern string
---@field spec PinwordsPatternSpec
---@field breaks integer line breaks in `raw`

---Only the most recently used buffer is indexed: jumps repeat in one buffer,
---and keeping a single copy bounds the memory held for large buffers.
---@type PinwordsJumpIndex|nil
local cache

---Buffers with a live nvim_buf_attach() subscription.
---@type table<integer, boolean>
local attached = {}

-- Small enough to re-read after an edit without a noticeable delay, large enough
-- to keep the number of chunks low. A chunk grown past twice this is split.
-- Tests lower it to put chunk edges between ordinary lines.
M.CHUNK_LINES = 1024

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

---Split `count` lines starting at `first` into unread chunks appended to `out`.
---@param out PinwordsJumpChunk[]
---@param first integer
---@param count integer
---@return nil
local function add_chunks(out, first, count)
  while count > 0 do
    local size = count > 2 * M.CHUNK_LINES and M.CHUNK_LINES or count
    out[#out + 1] = { first = first, count = size, line_starts = {}, holds = {}, hits = {} }
    first = first + size
    count = count - size
  end
end

---Position in sorted `chunks` of the chunk holding line `lnum`.
---@param chunks PinwordsJumpChunk[]
---@param lnum integer
---@return integer
local function chunk_at(chunks, lnum)
  local lo, hi = 1, #chunks
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if chunks[mid].first <= lnum then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return lo
end

---Replace the chunks touched by an edit with unread ones and move the rest.
---@param index PinwordsJumpIndex
---@param first integer    0-based first changed line
---@param last integer     end of the changed lines before the edit, exclusive
---@param new_last integer end of the changed lines after the edit, exclusive
---@return nil
local function apply_edit(index, first, last, new_last)
  local delta = new_last - last
  index.line_count = index.line_count + delta

  local chunks = index.chunks
  local from = chunk_at(chunks, first + 1)
  local to = last > first and chunk_at(chunks, last) or from
  local count = delta
  for i = from, to do
    count = count + chunks[i].count
  end

  -- Text spanning lines may start in an earlier chunk and end in the edit.
  for i = from - 1, 1, -1 do
    if chunks[i].first + chunks[i].count - 1 + index.breaks <= first then
      break
    end
    chunks[i].hits = {}
  end

  local fresh = {}
  add_chunks(fresh, chunks[from].first, count)
  if from == to and #fresh == 1 then
    chunks[from] = fresh[1]
  else
    local out = vim.list_slice(chunks, 1, from - 1)
    vim.list_extend(out, fresh)
    vim.list_extend(out, chunks, to + 1)
    index.chunks = out
  end

  if delta ~= 0 then
    for i = from + #fresh, #index.chunks do
      index.chunks[i].first = index.chunks[i].first + delta
    end
  end
end

---Keep the index of `buf` current while it is cached. Without a subscription
---(or after a missed change) the changedtick no longer matches and get()
---starts over.
---@param buf integer
---@return nil
local function attach(buf)
  if attached[buf] then
    return
  end

  local function forget()
    attached[buf] = nil
    if cache and cache.buf == buf then
      cache = nil
    end
  end

  attached[buf] = vim.api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, tick, first, last, new_last)
      if not cache or cache.buf ~= buf then
        attached[buf] = nil
        return true
      end
      -- 'inccommand' previews report changes without a changedtick.
      if not tick or not cache.tick or #cache.chunks == 0 then
        cache.tick = nil
        return
      end
      apply_edit(cache, first, last, new_last)
      cache.tick = tick
    end,
    on_changedtick = function(_, _, tick)
      if cache and cache.buf == buf and cache.tick then
        cache.tick = tick
      end
    end,
    on_reload = function()
      if cache and cache.buf == buf then
        cache = nil
      end
    end,
    on_detach = forget,
  }) or nil
end

---@param buf integer
---@return PinwordsJumpIndex
function M.get(buf)
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local iskeyword = vim.bo[buf].iskeyword
  -- Emptying a buffer is reported as removing every line although one empty
  -- line remains, hence the line count.
  local line_count = vim.api.nvim_buf_line_count(buf)
  if
    not (
      cache
      and cache.buf == buf
      and cache.tick == tick
      and cache.iskeyword == iskeyword
      and cache.line_count == line_count
    )
  then
    cache = {
      buf = buf,
      tick = tick,
      iskeyword = iskeyword,
      line_count = line_count,
      breaks = 0,
      chunks = {},
      classes = {},
      keys = {},
    }
    add_chunks(cache.chunks, 1, line_count)
    attach(buf)
  end
  return cache
end

---@return nil
function M.clear()
  cache = nil
end

---Read the lines of a chunk that has not been visited since its last edit.
---@param index PinwordsJumpIndex
---@param chunk PinwordsJumpChunk
---@return nil
local function read(index, chunk)
  if chunk.text then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(index.buf, chunk.first - 1, chunk.first - 1 + chunk.count, false)
  local offset = 1
  for i = 1, #lines do
    chunk.line_starts[i] = offset
    offset = offset + #lines[i] + 1
  end
  -- The trailing "\n" lets a pinned text ending in a line break match at the
  -- end of the last line, as `\n` does in Vim.
  lines[#lines + 1] = ""
  chunk.text = table.concat(lines, "\n")
end

---Position in `chunk.line_starts` of the line holding a byte offset.
---@param chunk PinwordsJumpChunk
---@param offset integer
---@return integer
local function line_at(chunk, offset)
  local starts = chunk.line_starts
  local lo, hi = 1, #starts
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if starts[mid] <= offset then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return lo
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

---The slot as a literal when it can be matched here exactly, as far as the
---pinned text alone decides; nil sends it to regex search.
---@param entry PinwordsSlot
---@return PinwordsJumpLiteral|nil
function M.literal(entry)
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
  local _, breaks = raw:gsub("\n", "")
  return { key = M.key(entry), raw = raw, pattern = entry.pattern, spec = spec, breaks = breaks }
end

---Whether the text searched for a case-insensitive literal holds a character
---that folds onto one of its letters, which only the regex search matches.
---@param chunk PinwordsJumpChunk
---@param tail string lines searched after the chunk
---@param literal PinwordsJumpLiteral
---@return boolean
local function has_folding_chars(chunk, tail, literal)
  if literal.spec.case_sensitive then
    return false
  end
  local folded = ascii_lower(literal.raw)
  for letter, char in pairs(FOLDS_TO_ASCII) do
    if folded:find(letter, 1, true) then
      if chunk.holds[char] == nil then
        chunk.holds[char] = chunk.text:find(char, 1, true) ~= nil
      end
      if chunk.holds[char] or tail:find(char, 1, true) then
        return true
      end
    end
  end
  return false
end

---Matches starting in the chunk, or false when it needs the regex search.
---@param index PinwordsJumpIndex
---@param chunk PinwordsJumpChunk
---@param literal PinwordsJumpLiteral
---@return PinwordsJumpHits|false
local function collect(index, chunk, literal)
  -- Text spanning lines may start in this chunk and end in a later one.
  local tail = ""
  if literal.breaks > 0 then
    local after = chunk.first - 1 + chunk.count
    local lines = vim.api.nvim_buf_get_lines(index.buf, after, after + literal.breaks, false)
    lines[#lines + 1] = ""
    tail = table.concat(lines, "\n")
    index.breaks = math.max(index.breaks, literal.breaks)
  end
  if has_folding_chars(chunk, tail, literal) then
    return false
  end

  local spec = literal.spec
  local text = chunk.text .. tail
  local haystack, needle = text, literal.raw
  if not spec.case_sensitive then
    chunk.lower = chunk.lower or ascii_lower(chunk.text)
    haystack, needle = chunk.lower .. ascii_lower(tail), ascii_lower(needle)
  end

  local hits = {}
  local len = #needle
  local init = 1
  while true do
    local start = haystack:find(needle, init, true)
    if not start or start > #chunk.text then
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
  for key in pairs(index.keys) do
    if not keep[key] then
      for _, chunk in ipairs(index.chunks) do
        chunk.hits[key] = nil
      end
      index.keys[key] = nil
    end
  end
end

---@param index PinwordsJumpIndex
---@param chunk PinwordsJumpChunk
---@param literal PinwordsJumpLiteral
---@return PinwordsJumpHits|false
local function chunk_hits(index, chunk, literal)
  local hits = chunk.hits[literal.key]
  if hits == nil then
    read(index, chunk)
    hits = collect(index, chunk, literal)
    chunk.hits[literal.key] = hits
    index.keys[literal.key] = true
  end
  return hits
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

---@param chunk PinwordsJumpChunk
---@param offset integer
---@return integer line_start, integer next_line_start
local function line_bounds(chunk, offset)
  local line = line_at(chunk, offset)
  return chunk.line_starts[line], chunk.line_starts[line + 1] or (#chunk.text + 1)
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

---First match a search reaches in one chunk, moving forward or backward from the
---byte offset `cursor`, or through the whole chunk when it is nil.
---@param chunk PinwordsJumpChunk
---@param hits PinwordsJumpHits
---@param cursor integer|nil
---@param forward boolean
---@return integer|nil
local function next_in_chunk(chunk, hits, cursor, forward)
  local offsets = hits.offsets
  if #offsets == 0 then
    return nil
  end

  -- Without the 'cpoptions' flag every match counts, so the nearest one is the
  -- answer.
  if not vim.o.cpoptions:find("c", 1, true) then
    if forward then
      return offsets[cursor and bound(offsets, cursor) or 1]
    end
    return offsets[cursor and bound(offsets, cursor, true) - 1 or #offsets]
  end

  local last = #offsets
  if cursor then
    local line_start, line_end = line_bounds(chunk, cursor)
    local chain = line_chain(hits, line_start, line_end)
    if forward then
      -- Later lines report their first match.
      return chain[bound(chain, cursor)] or offsets[bound(offsets, line_end, true)]
    end
    local best = chain[bound(chain, cursor, true) - 1]
    if best then
      return best
    end
    last = bound(offsets, line_start, true) - 1
  elseif forward then
    return offsets[1]
  end

  -- Earlier lines report their last match.
  if last == 0 then
    return nil
  end
  local last_chain = line_chain(hits, line_bounds(chunk, offsets[last]))
  return last_chain[#last_chain]
end

---The nearest match `searchpos()` with the literals' patterns and the "w" flag
---reaches from the cursor. Chunks are visited in travel order, so the search
---ends at the first one with a match. A literal that meets a chunk it cannot be
---matched in is reported back for regex search and no longer considered.
---@param index PinwordsJumpIndex
---@param literals PinwordsJumpLiteral[]
---@param cursor integer[] 1-based line and 0-based byte column
---@param forward boolean
---@return integer[]|nil pos 1-based line and 0-based byte column
---@return PinwordsJumpLiteral[] unsupported
function M.next_match(index, literals, cursor, forward)
  local chunks = index.chunks
  local current = chunk_at(chunks, cursor[1])
  read(index, chunks[current])
  local cursor_offset = chunks[current].line_starts[cursor[1] - chunks[current].first + 1] + cursor[2]

  local skipped, unsupported = {}, {}
  -- The cursor's chunk comes up twice: ahead of the cursor first, and in full
  -- once the search has wrapped around the buffer.
  for step = 0, #chunks do
    local chunk = chunks[(current - 1 + (forward and step or -step)) % #chunks + 1]
    local best
    for _, literal in ipairs(literals) do
      if not skipped[literal] then
        local hits = chunk_hits(index, chunk, literal)
        if hits then
          local offset = next_in_chunk(chunk, hits, step == 0 and cursor_offset or nil, forward)
          if offset and (not best or (forward and offset < best) or (not forward and offset > best)) then
            best = offset
          end
        else
          skipped[literal] = true
          unsupported[#unsupported + 1] = literal
        end
      end
    end

    if best then
      local line = line_at(chunk, best)
      return { chunk.first + line - 1, best - chunk.line_starts[line] }, unsupported
    end
    if #unsupported == #literals then
      break
    end
  end
  return nil, unsupported
end

return M
