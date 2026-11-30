---@class PinwordsPatternOpts
---@field whole_word boolean
---@field case_sensitive boolean

local M = {}

---@param text string
---@return string
local function escape_literal(text)
  local escaped = text:gsub("\\", "\\\\")
  escaped = escaped:gsub("\n", "\\n")
  escaped = escaped:gsub("\r", "\\r")
  return escaped
end

---Decide which ends of `raw` can carry a word boundary. `\<` and `\>` only
---ever match next to a keyword character, so wrapping text that starts or ends
---with a symbol (`-foo`, `foo-`) would make it impossible to match. A boundary
---is therefore applied only to ends that are keyword characters.
---@param raw string
---@return boolean left, boolean right
function M.word_boundaries(raw)
  local left = vim.fn.match(raw, "^\\k") == 0
  local right = vim.fn.match(raw, "\\k$") >= 0
  return left, right
end

---@class PinwordsPatternSpec
---@field case_sensitive boolean
---@field left boolean  `\<` guards the start
---@field right boolean `\>` guards the end

---Recover the match semantics of a pattern that build() produced for `raw`.
---The escaped raw text is matched explicitly because an escaped literal can end
---in `\>` on its own (pinning `foo\>` yields the body `foo\\>`), which a bare
---suffix test would mistake for a boundary marker.
---@param raw string
---@param pattern_text string
---@return PinwordsPatternSpec|nil spec nil when the pattern is not build()'s output for `raw`
function M.parse(raw, pattern_text)
  local flag, body = pattern_text:match("^\\V\\([cC])(.*)$")
  if not flag then
    return nil
  end
  local escaped = escape_literal(raw)

  for _, sides in ipairs({ { true, true }, { true, false }, { false, true }, { false, false } }) do
    local left, right = sides[1], sides[2]
    local expected = (left and "\\<" or "") .. escaped .. (right and "\\>" or "")
    if body == expected then
      return { case_sensitive = flag == "C", left = left, right = right }
    end
  end
  return nil
end

---Recover which ends of a saved pattern carry a word boundary.
---@param raw string
---@param pattern_text string
---@return boolean left, boolean right
function M.boundaries_of(raw, pattern_text)
  local spec = M.parse(raw, pattern_text)
  if spec then
    return spec.left, spec.right
  end

  -- The pattern was not produced by build() for this raw text; fall back to the
  -- boundaries build() would choose.
  return M.word_boundaries(raw)
end

---Escape text for use as a literal under `\V`.
---@param text string
---@return string
function M.escape(text)
  return escape_literal(text)
end

---@param raw string
---@param opts PinwordsPatternOpts
---@return string
function M.build(raw, opts)
  local prefix = "\\V"
  if opts.case_sensitive then
    prefix = prefix .. "\\C"
  else
    prefix = prefix .. "\\c"
  end

  local body = escape_literal(raw)
  if opts.whole_word then
    local left, right = M.word_boundaries(raw)
    if left then
      body = "\\<" .. body
    end
    if right then
      body = body .. "\\>"
    end
  end

  return prefix .. body
end

return M
