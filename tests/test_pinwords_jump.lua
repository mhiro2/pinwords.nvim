local MiniTest = require("mini.test")
local helpers = require("tests.test_helpers")

local T = helpers.create_test_set()

T["jump_next moves to next occurrence"] = function()
  helpers.setup_buffer({ "foo bar foo baz foo" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  -- Cursor is on first "foo", should jump to second
  local success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 1)
  MiniTest.expect.equality(pos[2], 8) -- "foo bar [f]oo"
end

T["jump_prev moves to previous occurrence"] = function()
  helpers.setup_buffer({ "foo bar foo baz foo" })
  vim.api.nvim_win_set_cursor(0, { 1, 16 }) -- Last "foo"

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  local success = pinwords.jump_prev()
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 1)
  MiniTest.expect.equality(pos[2], 8) -- "foo bar [f]oo"
end

T["jump_next with slot jumps only to that slot"] = function()
  helpers.setup_buffer({ "foo bar baz qux foo bar" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  pinwords.set(2, { raw = "bar" })

  -- Jump to next occurrence of slot 2 (bar)
  local success = pinwords.jump_next(2)
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 1)
  MiniTest.expect.equality(pos[2], 4) -- "foo [b]ar"
end

T["jump_prev with slot jumps only to that slot"] = function()
  helpers.setup_buffer({ "foo bar baz foo bar" })
  vim.api.nvim_win_set_cursor(0, { 1, 18 }) -- At end

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  pinwords.set(2, { raw = "bar" })

  -- Jump to previous occurrence of slot 1 (foo)
  local success = pinwords.jump_prev(1)
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 1)
  MiniTest.expect.equality(pos[2], 12) -- "foo bar baz [f]oo"
end

T["jump_next wraps to beginning at end of file"] = function()
  helpers.setup_buffer({ "foo", "bar", "foo" })
  vim.api.nvim_win_set_cursor(0, { 3, 0 }) -- Last "foo"

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  local success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 1) -- Wrapped to first line
  MiniTest.expect.equality(pos[2], 0)
end

T["jump_prev wraps to end at beginning of file"] = function()
  helpers.setup_buffer({ "foo", "bar", "foo" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 }) -- First "foo"

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  local success = pinwords.jump_prev()
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 3) -- Wrapped to last line
  MiniTest.expect.equality(pos[2], 0)
end

T["jump_next notifies when no pinned words"] = function()
  helpers.setup_buffer({ "foo bar baz" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.clear_all()

  local notified = false
  local orig_notify = vim.notify
  vim.notify = function(msg, _level)
    if msg:match("no pinned words") then
      notified = true
    end
  end

  local success = pinwords.jump_next()
  vim.notify = orig_notify

  MiniTest.expect.equality(success, false)
  MiniTest.expect.equality(notified, true)
end

T["jump_prev notifies when no pinned words"] = function()
  helpers.setup_buffer({ "foo bar baz" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.clear_all()

  local notified = false
  local orig_notify = vim.notify
  vim.notify = function(msg, _level)
    if msg:match("no pinned words") then
      notified = true
    end
  end

  local success = pinwords.jump_prev()
  vim.notify = orig_notify

  MiniTest.expect.equality(success, false)
  MiniTest.expect.equality(notified, true)
end

T["jump_next jumps to any pinned word when multiple pins"] = function()
  helpers.setup_buffer({ "apple banana cherry apple banana cherry" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "apple" })
  pinwords.set(2, { raw = "cherry" })

  -- First jump should find banana... no wait, banana is not pinned
  -- First jump from "apple" should find "cherry"
  local success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 1)
  MiniTest.expect.equality(pos[2], 13) -- "[c]herry"
end

T["jump sets jumplist mark"] = function()
  helpers.setup_buffer({ "foo", "bar", "foo", "baz", "foo" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  -- Remember initial position
  local initial_pos = vim.api.nvim_win_get_cursor(0)

  -- Jump forward
  pinwords.jump_next()
  local after_jump = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(after_jump[1], 3)

  -- Jump back using Ctrl-O (jumplist)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-o>", true, false, true), "nx", false)
  local after_back = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(after_back[1], initial_pos[1])
end

T["jump_next with invalid slot returns false"] = function()
  helpers.setup_buffer({ "foo bar baz" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  -- Slot 99 is invalid (default max is 9)
  local notified = false
  local orig_notify = vim.notify
  vim.notify = function(msg, _level)
    if msg:match("must be an integer between") then
      notified = true
    end
  end

  local success = pinwords.jump_next(99)
  vim.notify = orig_notify

  MiniTest.expect.equality(success, false)
  MiniTest.expect.equality(notified, true)
end

T["jump_next with empty slot returns false"] = function()
  helpers.setup_buffer({ "foo bar baz" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  -- Slot 2 is empty
  local notified = false
  local orig_notify = vim.notify
  vim.notify = function(msg, _level)
    if msg:match("no pinned words") then
      notified = true
    end
  end

  local success = pinwords.jump_next(2)
  vim.notify = orig_notify

  MiniTest.expect.equality(success, false)
  MiniTest.expect.equality(notified, true)
end

T["jump works across multiple lines"] = function()
  helpers.setup_buffer({
    "function foo()",
    "  local bar = 1",
    "  return foo + bar",
    "end",
  })
  vim.api.nvim_win_set_cursor(0, { 1, 9 }) -- On "foo" in first line

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  local success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)

  local pos = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(pos[1], 3) -- Line 3
  MiniTest.expect.equality(pos[2], 9) -- "  return [f]oo"
end

T["jump_next preserves mixed case sensitivity per slot"] = function()
  helpers.setup_buffer({ "foo Foo BAR bar" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "Foo", case_sensitive = true })
  pinwords.set(2, { raw = "bar", case_sensitive = false })

  local success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[2], 4) -- "foo [F]oo BAR bar"

  success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[2], 8) -- "foo Foo [B]AR bar"

  success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[2], 12) -- "foo Foo BAR [b]ar"

  success = pinwords.jump_next()
  MiniTest.expect.equality(success, true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[2], 4) -- Wrap to "Foo", not "foo"
end

T["jump_next visits every slot in buffer order with whole-word bodies"] = function()
  helpers.setup_buffer({ "qux bar foobar foo", "baz" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo", whole_word = true })
  pinwords.set(2, { raw = "bar", whole_word = true })
  pinwords.set(3, { raw = "missing", whole_word = true })
  pinwords.set(4, { raw = "baz", whole_word = false })

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 4 }) -- "qux [b]ar"

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 15 }) -- skips "foobar", lands on "[f]oo"

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 2, 0 }) -- "[b]az"

  MiniTest.expect.equality(pinwords.jump_prev(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 15 })

  MiniTest.expect.equality(pinwords.jump_prev(2), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 4 })
end

T["jump_next handles very long pinned text"] = function()
  local long_a = string.rep("a", 3000)
  local long_b = string.rep("b", 3000)
  helpers.setup_buffer({ long_a, long_b })

  local pinwords = require("pinwords")
  pinwords.setup({ slots = 9 })
  pinwords.set(1, { raw = long_a, whole_word = false })
  pinwords.set(2, { raw = long_b, whole_word = false })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 2, 0 })

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 0 })
end

---Build `count` filler lines and put `text` on the given 1-based lines.
---@param count integer
---@param placements table<integer, string>
---@return string[]
local function filler_lines(count, placements)
  local lines = {}
  for i = 1, count do
    lines[i] = placements[i] or ("filler " .. i)
  end
  return lines
end

T["jump_next finds a match far beyond the first search window"] = function()
  helpers.setup_buffer(filler_lines(5000, { [4000] = "x foo" }))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 4000, 2 })

  MiniTest.expect.equality(pinwords.jump_prev(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 4000, 2 }) -- wraps onto itself
end

T["jump picks the nearest match across case groups at window edges"] = function()
  -- 128 is the last line of the first window, 129 the first line of the next.
  helpers.setup_buffer(filler_lines(1000, {
    [128] = "foo",
    [129] = "Bar",
    [500] = "Bar foo",
  }))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "Bar", case_sensitive = true })
  pinwords.set(2, { raw = "foo", case_sensitive = false })

  local expected = { { 128, 0 }, { 129, 0 }, { 500, 0 }, { 500, 4 }, { 128, 0 } }
  for _, pos in ipairs(expected) do
    MiniTest.expect.equality(pinwords.jump_next(), true)
    MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), pos)
  end

  for _, pos in ipairs({ { 500, 4 }, { 500, 0 }, { 129, 0 }, { 128, 0 }, { 500, 4 } }) do
    MiniTest.expect.equality(pinwords.jump_prev(), true)
    MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), pos)
  end
end

T["jump_next wraps to an earlier match on the cursor line"] = function()
  helpers.setup_buffer(filler_lines(300, { [200] = "foo bar" }))
  vim.api.nvim_win_set_cursor(0, { 200, 4 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 200, 0 })

  -- The only match is under the cursor: wrapping lands back on it.
  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 200, 0 })
end

T["jump_prev wraps to a later match on the cursor line"] = function()
  helpers.setup_buffer(filler_lines(300, { [100] = "bar foo" }))
  vim.api.nvim_win_set_cursor(0, { 100, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  MiniTest.expect.equality(pinwords.jump_prev(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 100, 4 })

  MiniTest.expect.equality(pinwords.jump_prev(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 100, 4 })
end

T["jump_prev wraps to a match at the very end of the buffer"] = function()
  -- The match is the last (multibyte) character of the last line.
  helpers.setup_buffer(filler_lines(300, { [300] = "foo あ" }))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "あ", whole_word = false })

  MiniTest.expect.equality(pinwords.jump_prev(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 300, 4 })
end

T["jump respects a count prefix across window edges and wraps"] = function()
  helpers.setup_buffer(filler_lines(1000, { [10] = "foo", [600] = "foo", [900] = "foo" }))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  vim.keymap.set("n", "<Plug>(test-next)", pinwords.jump_next)
  vim.keymap.set("n", "<Plug>(test-prev)", pinwords.jump_prev)

  local function press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
  end

  press("3<Plug>(test-next)")
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 900, 0 })

  press("2<Plug>(test-next)")
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 600, 0 })

  press("2<Plug>(test-prev)")
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 900, 0 })

  vim.keymap.del("n", "<Plug>(test-next)")
  vim.keymap.del("n", "<Plug>(test-prev)")
end

T["jump_next leaves cursor and view untouched when nothing matches"] = function()
  helpers.setup_buffer(filler_lines(2000, {}))
  vim.api.nvim_win_set_cursor(0, { 700, 3 })
  local before = vim.fn.winsaveview()

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  local orig_notify = vim.notify
  vim.notify = function() end
  local success = pinwords.jump_next()
  vim.notify = orig_notify

  MiniTest.expect.equality(success, false)
  MiniTest.expect.equality(vim.fn.winsaveview(), before)
end

---Map <Plug> keys to the any-slot and per-slot jumps for typeahead tests.
---@return fun() unmap
local function map_jump_keys()
  local pinwords = require("pinwords")
  vim.keymap.set("n", "<Plug>(test-next)", pinwords.jump_next)
  vim.keymap.set("n", "<Plug>(test-prev)", pinwords.jump_prev)
  vim.keymap.set("n", "<Plug>(test-next-1)", function()
    pinwords.jump_next(1)
  end)
  vim.keymap.set("n", "<Plug>(test-next-2)", function()
    pinwords.jump_next(2)
  end)
  return function()
    vim.keymap.del("n", "<Plug>(test-next)")
    vim.keymap.del("n", "<Plug>(test-prev)")
    vim.keymap.del("n", "<Plug>(test-next-1)")
    vim.keymap.del("n", "<Plug>(test-next-2)")
  end
end

T["keys after a jump act on the jump target"] = function()
  helpers.setup_buffer({ "foo---foo" })
  require("pinwords").set(1, { raw = "foo", whole_word = false })
  local unmap = map_jump_keys()

  vim.cmd([[execute "normal \<Plug>(test-next)x"]])
  unmap()

  MiniTest.expect.equality(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "foo---oo" })
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 6 })
end

T["keys after a backward jump act on the jump target"] = function()
  helpers.setup_buffer({ "foo---foo" })
  vim.api.nvim_win_set_cursor(0, { 1, 6 })
  require("pinwords").set(1, { raw = "foo", whole_word = false })
  local unmap = map_jump_keys()

  vim.cmd([[execute "normal \<Plug>(test-prev)x"]])
  unmap()

  MiniTest.expect.equality(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "oo---foo" })
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 0 })
end

T["consecutive jumps to different slots run in order"] = function()
  helpers.setup_buffer({ "start foo bar foo bar" })
  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  pinwords.set(2, { raw = "bar" })
  local unmap = map_jump_keys()

  vim.cmd([[execute "normal \<Plug>(test-next-1)\<Plug>(test-next-2)"]])
  unmap()

  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 10 }) -- first "bar"
end

T["jump inside a macro keeps the recorded key order"] = function()
  helpers.setup_buffer({ "foo---foo---foo" })
  require("pinwords").set(1, { raw = "foo", whole_word = false })
  local unmap = map_jump_keys()

  vim.fn.setreg("q", vim.api.nvim_replace_termcodes("<Plug>(test-next)x", true, false, true))
  vim.cmd("normal 2@q")
  unmap()

  MiniTest.expect.equality(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "foo---oo---oo" })
end

T["counted jump records only the starting position"] = function()
  helpers.setup_buffer({ "foo", "bar", "foo", "bar", "foo" })
  vim.cmd("clearjumps")
  require("pinwords").set(1, { raw = "foo" })
  local unmap = map_jump_keys()

  vim.cmd([[execute "normal 2\<Plug>(test-next)"]])
  unmap()

  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 5, 0 })
  local jumps = vim.fn.getjumplist()[1]
  MiniTest.expect.equality(#jumps, 1)
  MiniTest.expect.equality(jumps[1].lnum, 1)
end

T["failed jump adds no jumplist entry"] = function()
  helpers.setup_buffer({ "foo", "bar" })
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd("clearjumps")

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "baz" })

  local orig_notify = vim.notify
  vim.notify = function() end
  local success = pinwords.jump_next()
  vim.notify = orig_notify

  MiniTest.expect.equality(success, false)
  -- Leave the line so a recorded entry would not be merged with the cursor.
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  MiniTest.expect.equality(#vim.fn.getjumplist()[1], 0)
end

---Expect jump_next/jump_prev on `slot` to land where `searchpos()` with the
---slot's own pattern does, from every cursor position in the buffer.
---@param slot integer
local function expect_jumps_match_searchpos(slot)
  local pinwords = require("pinwords")
  local pattern_text = pinwords.list()[slot].pattern
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)

  for lnum, line in ipairs(lines) do
    for col = 0, math.max(#line - 1, 0) do
      local byte = line:byte(col + 1)
      if not byte or byte < 0x80 or byte >= 0xC0 then
        for _, case in ipairs({ { pinwords.jump_next, "nw" }, { pinwords.jump_prev, "nbw" } }) do
          vim.api.nvim_win_set_cursor(0, { lnum, col })
          local start = vim.api.nvim_win_get_cursor(0)
          local expected = vim.fn.searchpos(pattern_text, case[2])
          local found = case[1](slot)

          local label = ("%s from %s"):format(case[2], vim.inspect(start))
          if expected[1] == 0 then
            MiniTest.expect.equality({ label, found }, { label, false })
          else
            MiniTest.expect.equality(
              { label, vim.api.nvim_win_get_cursor(0) },
              { label, { expected[1], expected[2] - 1 } }
            )
          end
        end
      end
    end
  end
end

---Run fn with the literal index split into chunks of `lines` lines.
---@param lines integer
---@param fn fun()
local function with_chunk_lines(lines, fn)
  local index = require("pinwords.jump.index")
  local saved = index.CHUNK_LINES
  index.CHUNK_LINES = lines
  index.clear()
  local ok, err = pcall(fn)
  index.CHUNK_LINES = saved
  index.clear()
  if not ok then
    error(err, 0)
  end
end

---@param codepoint integer
---@return string
local function u(codepoint)
  return vim.fn.nr2char(codepoint)
end

local searchpos_cases = {
  { "CJK and emoji neighbors", { "一foo foo一 😀foo foo😀 foo" }, "foo", {} },
  { "latin-1 neighbors", { "éfoo fooé " .. u(0xA0) .. "foo" .. u(0xA0) .. " foo" }, "foo", {} },
  { "composing character after a hit", { "foo" .. u(0x301) .. " foo xfoo" .. u(0x301) .. "foo foo" }, "foo", {} },
  {
    "composing character after a partial hit",
    { "foo" .. u(0x301) .. " foo xfoo" .. u(0x301) .. "foo" },
    "foo",
    { whole_word = false },
  },
  {
    "composing characters inside the pinned text",
    { "x a" .. u(0x301) .. u(0x300) .. " a" .. u(0x301) .. " a" },
    "a" .. u(0x301),
    { case_sensitive = true, whole_word = false },
  },
  { "composing character at a line start", { u(0x301) .. "foo foo" }, "foo", {} },
  {
    "composing character after a line break",
    { "xfoo", u(0x301) .. "bar", "foo" },
    "foo\n",
    { whole_word = false },
  },
  { "composing character before a hit", { "a" .. u(0x301) .. "foo foo" }, "foo", {} },
  { "overlapping hits", { "aaaa aa", "aaa" }, "aa", { whole_word = false } },
  { "case folding", { "FOO foo fOo xFoo" }, "Foo", {} },
  { "case-sensitive non-ASCII", { "日本語 日本 にほん日本" }, "日本", { case_sensitive = true } },
  { "case-insensitive non-ASCII", { "ärger ÄRGER Ärger xärger" }, "Ärger", {} },
  { "kelvin sign folds onto k", { u(0x212A) .. "ey key KEY" }, "key", {} },
  { "long s folds onto s", { u(0x17F) .. "et set SET" }, "set", {} },
  { "symbol at an end", { "x-foo -foo foo- -foox" }, "-foo", {} },
  { "multi-line text", { "foo", "bar foo", "bar", "foo" }, "foo\nbar", { whole_word = false } },
  { "text ending in a line break", { "bar", "x", "bar" }, "bar\n", { whole_word = false } },
  { "tabs and empty lines", { "\tfoo\t", "", "foo" }, "foo", {} },
}

for _, case in ipairs(searchpos_cases) do
  T["jump matches searchpos: " .. case[1]] = function()
    helpers.setup_buffer(case[2])
    local opts = vim.tbl_extend("force", { raw = case[3] }, case[4])
    require("pinwords").set(1, opts)
    expect_jumps_match_searchpos(1)
    -- Again with matches and context split across chunks.
    helpers.setup_buffer(vim.list_extend(vim.list_extend({ "", "x" }, case[2]), case[2]))
    with_chunk_lines(1, function()
      expect_jumps_match_searchpos(1)
    end)
  end
end

T["jump matches searchpos after 'iskeyword' changes"] = function()
  helpers.setup_buffer({ "xfoo-bar foo-bar foo-barx foo" })
  vim.opt_local.iskeyword:append("-")
  require("pinwords").set(1, { raw = "foo-bar" })
  expect_jumps_match_searchpos(1)

  vim.opt_local.iskeyword:remove("-")
  expect_jumps_match_searchpos(1)
end

T["jump matches searchpos when only lower-case letters are keyword characters"] = function()
  helpers.setup_buffer({ "x FOO foo Foo xfoo" })
  vim.opt_local.iskeyword = "97-122"
  require("pinwords").set(1, { raw = "foo" })
  expect_jumps_match_searchpos(1)
end

T["jump matches searchpos with overlapping hits when 'cpoptions' lacks c"] = function()
  helpers.setup_buffer({ "aaaa aa", "aaa" })
  local saved = vim.o.cpoptions
  vim.opt.cpoptions:remove("c")
  local ok, err = pcall(function()
    require("pinwords").set(1, { raw = "aa", whole_word = false })
    expect_jumps_match_searchpos(1)
  end)
  vim.o.cpoptions = saved
  if not ok then
    error(err, 0)
  end
end

T["literal index leaves case folding beyond ASCII to regex search"] = function()
  helpers.setup_buffer({ "key Ärger" })
  local index = require("pinwords.jump.index")
  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "key" })
  pinwords.set(2, { raw = "Ärger" })
  pinwords.set(3, { raw = "Ärger", case_sensitive = true })
  local slots = pinwords.list()

  local literal = index.literal(slots[1])
  MiniTest.expect.equality(literal ~= nil, true)
  MiniTest.expect.equality(index.literal(slots[2]), nil)
  MiniTest.expect.equality(index.literal(slots[3]) ~= nil, true)

  local idx = index.get(vim.api.nvim_get_current_buf())
  local pos, unsupported = index.next_match(idx, { literal }, { 1, 0 }, true)
  MiniTest.expect.equality({ pos, unsupported }, { { 1, 0 }, {} })

  -- KELVIN SIGN folds onto "k", so lines holding one need the regex search.
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "key " .. u(0x212A) .. "ey" })
  idx = index.get(vim.api.nvim_get_current_buf())
  pos, unsupported = index.next_match(idx, { literal }, { 1, 0 }, true)
  MiniTest.expect.equality(pos, nil)
  MiniTest.expect.equality(unsupported, { literal })
end

T["literal index drops matches of slots that are no longer pinned"] = function()
  helpers.setup_buffer({ "foo bar" })
  local index = require("pinwords.jump.index")
  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  pinwords.jump_next()
  local old_key = index.key(pinwords.list()[1])

  pinwords.set(1, { raw = "bar" })
  pinwords.jump_next()

  local idx = index.get(vim.api.nvim_get_current_buf())
  local hits = idx.chunks[1].hits
  MiniTest.expect.equality(hits[old_key], nil)
  MiniTest.expect.equality(hits[index.key(pinwords.list()[1])] ~= nil, true)
end

T["clearing every pin releases the literal index"] = function()
  helpers.setup_buffer({ "foo bar" })
  local index = require("pinwords.jump.index")
  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  pinwords.jump_next()
  local idx = index.get(vim.api.nvim_get_current_buf())

  pinwords.clear(1)
  MiniTest.expect.equality(index.get(vim.api.nvim_get_current_buf()) == idx, false)
end

T["jump sees edits made after the previous jump"] = function()
  helpers.setup_buffer({ "foo x", "y" })
  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })

  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 1, 0 })

  vim.api.nvim_buf_set_lines(0, 1, 2, false, { "y foo" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 2, 2 })
end

T["jump reads only the chunks between the cursor and the match"] = function()
  helpers.setup_buffer(filler_lines(100, { [15] = "foo", [95] = "foo" }))
  local index = require("pinwords.jump.index")
  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  pinwords.set(2, { raw = "missing" })

  with_chunk_lines(10, function()
    local function read_chunks()
      local read = {}
      for i, chunk in ipairs(index.get(vim.api.nvim_get_current_buf()).chunks) do
        read[#read + 1] = chunk.text and i or nil
      end
      return read
    end

    MiniTest.expect.equality(pinwords.jump_next(), true)
    MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 15, 0 })
    MiniTest.expect.equality(read_chunks(), { 1, 2 })

    -- An edit drops the chunk it touches and keeps the others.
    vim.api.nvim_buf_set_lines(0, 2, 3, false, { "a", "b" })
    MiniTest.expect.equality(read_chunks(), { 2 })
    MiniTest.expect.equality(pinwords.jump_prev(), true)
    MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 96, 0 })
  end)
end

-- Edits through every path that reports changed lines differently.
local random_edits = {
  function(line, last, text)
    vim.api.nvim_buf_set_lines(0, line - 1, last, false, { text, "bar", text })
  end,
  function(line, last)
    vim.api.nvim_buf_set_lines(0, line - 1, last, false, {})
  end,
  function(line, _, text)
    vim.fn.append(line, { text })
  end,
  function(line, _, text)
    vim.fn.setline(line, text)
  end,
  function(line, last)
    vim.cmd(("%dmove %d"):format(line, last))
  end,
  function(line, last)
    vim.cmd(("%d,%dcopy $"):format(line, last))
  end,
  function(line, last)
    vim.cmd(("silent! %d,%djoin"):format(line, last))
  end,
  function(line, last)
    vim.cmd(("silent! %d,%dsubstitute/bar/bar\\rfoo/g"):format(line, last))
  end,
  function()
    vim.cmd("silent! undo")
  end,
  function()
    vim.cmd("silent! undo 0 | silent! redo")
  end,
  function()
    vim.cmd("silent! global/^x/delete _")
  end,
  function()
    vim.cmd("silent! %delete _")
  end,
}

T["jump matches searchpos through random edits"] = function()
  local pinwords = require("pinwords")
  local texts = { "foo", "x foo bar", "bar", "", "Foo xfoo", "bar foo", "x " .. u(0x212A), "日本 foo" }
  -- A fixed generator keeps failures reproducible.
  local seed = 1
  local function random(n)
    seed = (seed * 16807) % 2147483647
    return seed % n + 1
  end

  pinwords.set(1, { raw = "foo" })
  pinwords.set(2, { raw = "foo\nbar", whole_word = false })
  pinwords.set(3, { raw = "k" })
  pinwords.set(4, { raw = "bar\n\nfoo", whole_word = false, case_sensitive = true })

  helpers.with_notify_override(function()
    with_chunk_lines(3, function()
      for step = 1, 1500 do
        local count = vim.api.nvim_buf_line_count(0)
        if count < 5 or count > 60 then
          local lines = {}
          for i = 1, 30 do
            lines[i] = texts[random(#texts)]
          end
          vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
          count = #lines
        end
        local line = random(count)
        local edit = random(#random_edits)
        random_edits[edit](line, math.min(count, line + random(8) - 1), texts[random(#texts)])

        -- Skip some checks so that several edits reach the index at once.
        if random(3) > 1 then
          local slot = random(4)
          local forward = random(2) == 1
          line = random(vim.api.nvim_buf_line_count(0))
          vim.api.nvim_win_set_cursor(0, { line, 0 })
          local expected = vim.fn.searchpos(pinwords.list()[slot].pattern, forward and "nw" or "nbw")
          local found = (forward and pinwords.jump_next or pinwords.jump_prev)(slot)
          local cursor = vim.api.nvim_win_get_cursor(0)
          local label = ("step %d edit %d slot %d"):format(step, edit, slot)
          MiniTest.expect.equality({ label, found }, { label, expected[1] > 0 })
          if found then
            MiniTest.expect.equality({ label, cursor }, { label, { expected[1], expected[2] - 1 } })
          end
        end
      end
    end)
  end)
end

T["jump sees the new text after the buffer is reloaded"] = function()
  local path = vim.fn.tempname()
  vim.fn.writefile({ "foo", "x", "y" }, path)
  vim.cmd("edit " .. vim.fn.fnameescape(path))
  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "foo" })
  pinwords.jump_next()

  vim.fn.writefile({ "x", "y", "z foo" }, path)
  vim.cmd("edit!")
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 3, 2 })

  -- Edits after the reload still reach the index.
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "new" })
  MiniTest.expect.equality(pinwords.jump_next(), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 4, 2 })
  vim.cmd("bwipeout!")
  vim.fn.delete(path)
end

T["jump mixes index and regex slots at window edges"] = function()
  helpers.setup_buffer(filler_lines(1000, {
    [128] = "foo",
    [129] = "Ärger",
    [500] = "ärger foo",
  }))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local pinwords = require("pinwords")
  pinwords.set(1, { raw = "Ärger" })
  pinwords.set(2, { raw = "foo" })

  for _, pos in ipairs({ { 128, 0 }, { 129, 0 }, { 500, 0 }, { 500, 7 }, { 128, 0 } }) do
    MiniTest.expect.equality(pinwords.jump_next(), true)
    MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), pos)
  end

  for _, pos in ipairs({ { 500, 7 }, { 500, 0 }, { 129, 0 }, { 128, 0 }, { 500, 7 } }) do
    MiniTest.expect.equality(pinwords.jump_prev(), true)
    MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), pos)
  end
end

return T
