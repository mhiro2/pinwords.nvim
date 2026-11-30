local MiniTest = require("mini.test")

-- Drawing is checked in a child Neovim: decoration providers only run when
-- the screen is really redrawn, which the test runner's own instance does not
-- do reliably while it is still starting up.
local child = MiniTest.new_child_neovim()

-- Installed in the child: redraw and record the highlights pinwords draws as
-- sorted, distinct { row, col, end_col, group, priority } spans of `buf`.
-- Flashes are left out unless `with_flash` is set.
local RECORDER = [[
_G.drawn = function(buf, with_flash)
  if buf == nil or buf == vim.NIL then
    buf = vim.api.nvim_get_current_buf()
  end
  local ns = vim.api.nvim_get_namespaces().pinwords
  local seen, list = {}, {}
  local orig = vim.api.nvim_buf_set_extmark
  vim.api.nvim_buf_set_extmark = function(b, mark_ns, row, col, opts)
    -- An end-of-line cell is recorded as a zero-width span of "eol <group>".
    local group = opts.hl_group or ("eol " .. opts.virt_text[1][2])
    local end_col = opts.end_col or col
    if mark_ns == ns and b == buf and (with_flash or not group:find("PinWordFlash", 1, true)) then
      local key = table.concat({ row, col, end_col, group }, ":")
      if not seen[key] then
        seen[key] = true
        list[#list + 1] = { row, col, end_col, group, opts.priority }
      end
    end
    return orig(b, mark_ns, row, col, opts)
  end
  local ok, err = pcall(vim.cmd, "redraw!")
  vim.api.nvim_buf_set_extmark = orig
  if not ok then
    error(err)
  end
  table.sort(list, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    if a[2] ~= b[2] then
      return a[2] < b[2]
    end
    return a[4] < b[4]
  end)
  return list
end

---A line far wider than the window, with `word` at the given byte columns.
_G.long_line = function(width, cols, word)
  local chars = {}
  for i = 1, width do
    chars[i] = "."
  end
  for _, col in ipairs(cols) do
    for i = 1, #word do
      chars[col + i] = word:sub(i, i)
    end
  end
  return table.concat(chars)
end
]]

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "tests/minimal_init.lua" })
      child.lua(RECORDER)
      child.lua([[require("pinwords").setup({ flash = { enabled = false } })]])
    end,
    post_once = child.stop,
  },
})

---@param lines string[]
local function set_lines(lines)
  child.api.nvim_buf_set_lines(0, 0, -1, false, lines)
end

---@param slot integer
---@param opts table
local function pin(slot, opts)
  child.lua("require('pinwords').set(...)", { slot, opts })
end

---@param buf? integer
---@return table[]
local function drawn(buf)
  return child.lua_get("_G.drawn(...)", { buf or vim.NIL })
end

---Spans without their priorities.
---@param buf? integer
---@return table[]
local function spans(buf)
  local list = drawn(buf)
  for _, span in ipairs(list) do
    span[5] = nil
  end
  return list
end

---@param lines_fn_args table arguments for _G.long_line in the child
local function set_long_line(lines_fn_args)
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { _G.long_line(...) })", lines_fn_args)
end

T["pinned words are drawn with whole-word and case rules"] = function()
  set_lines({ "foo foobar xfoo FOO", "Bar bar" })
  pin(1, { raw = "foo" })
  pin(2, { raw = "bar", case_sensitive = true, whole_word = false })

  MiniTest.expect.equality(spans(), {
    { 0, 0, 3, "PinWord1" },
    { 0, 7, 10, "PinWord2" },
    { 0, 16, 19, "PinWord1" },
    { 1, 4, 7, "PinWord2" },
  })
end

T["pins draw above other decorations and the cursor word"] = function()
  set_lines({ "foo" })
  pin(1, { raw = "foo" })
  child.lua("require('pinwords').cword_toggle()")

  local pin_priority = child.lua_get("require('pinwords.matcher').PIN_PRIORITY")
  local cword_priority = child.lua_get("require('pinwords.matcher').CWORD_PRIORITY")
  MiniTest.expect.equality(drawn(), {
    { 0, 0, 3, "PinWord1", pin_priority },
    { 0, 0, 3, "PinWordCword", cword_priority },
  })
  MiniTest.expect.equality(pin_priority > cword_priority, true)
  MiniTest.expect.equality(cword_priority > child.lua_get("vim.hl.priorities.user"), true)
end

T["pins reach every window, including ones opened later"] = function()
  set_lines({ "foo" })
  local first_buf = child.api.nvim_get_current_buf()
  pin(1, { raw = "foo" })

  child.cmd("noautocmd vsplit")
  child.cmd("noautocmd new")
  set_lines({ "x foo" })
  local other_buf = child.api.nvim_get_current_buf()

  MiniTest.expect.equality(spans(first_buf), { { 0, 0, 3, "PinWord1" } })
  MiniTest.expect.equality(spans(other_buf), { { 0, 2, 5, "PinWord1" } })
end

T["clearing a pin stops drawing it"] = function()
  set_lines({ "foo bar" })
  pin(1, { raw = "foo" })
  pin(2, { raw = "bar" })
  MiniTest.expect.equality(#spans(), 2)

  child.lua("require('pinwords').clear(1)")
  MiniTest.expect.equality(spans(), { { 0, 4, 7, "PinWord2" } })

  child.lua("require('pinwords').clear_all()")
  MiniTest.expect.equality(spans(), {})
end

T["edits and 'iskeyword' changes are drawn on the next redraw"] = function()
  set_lines({ "foo bar", "foo-bar" })
  pin(1, { raw = "foo" })
  MiniTest.expect.equality(spans(), { { 0, 0, 3, "PinWord1" }, { 1, 0, 3, "PinWord1" } })

  child.api.nvim_buf_set_lines(0, 0, 1, false, { "bar foo" })
  MiniTest.expect.equality(spans(), { { 0, 4, 7, "PinWord1" }, { 1, 0, 3, "PinWord1" } })

  child.lua("vim.opt_local.iskeyword:append('-')")
  MiniTest.expect.equality(spans(), { { 0, 4, 7, "PinWord1" } })
end

T["pinned text spanning lines is drawn on each line it covers"] = function()
  set_lines({ "x foo", "bar y", "foo", "baz", "foo", "bar" })
  pin(1, { raw = "foo\nbar", whole_word = false })

  MiniTest.expect.equality(spans(), {
    { 0, 2, 5, "PinWord1" },
    { 0, 5, 5, "eol PinWord1" },
    { 1, 0, 3, "PinWord1" },
    { 4, 0, 3, "PinWord1" },
    { 4, 3, 3, "eol PinWord1" },
    { 5, 0, 3, "PinWord1" },
  })
end

T["line breaks covered by pinned text keep the 'listchars' eol glyph"] = function()
  set_lines({ "foo", "bar" })
  child.wo.list = true
  child.wo.listchars = "eol:$"
  pin(1, { raw = "foo\nbar", whole_word = false })
  child.lua("require('pinwords.flash').clear_all()")

  local screenshot = child.get_screenshot()
  MiniTest.expect.equality(screenshot.text[1][4], "$")
  MiniTest.expect.equality(screenshot.attr[1][4], screenshot.attr[1][1])
end

T["each buffer is matched with its own 'iskeyword'"] = function()
  set_lines({ "foo-bar" })
  child.cmd("noautocmd vnew")
  set_lines({ "foo-bar" })
  local dashed = child.api.nvim_get_current_buf()
  child.lua("vim.opt_local.iskeyword:append('-')")
  child.cmd("noautocmd wincmd l")
  local plain = child.api.nvim_get_current_buf()
  pin(1, { raw = "foo" })

  MiniTest.expect.equality(spans(plain), { { 0, 0, 3, "PinWord1" } })
  MiniTest.expect.equality(spans(dashed), {})
end

T["pinned text spanning lines highlights the line breaks it covers"] = function()
  set_lines({ "foo", "", "bar" })
  pin(1, { raw = "foo\n\nbar", whole_word = false })
  child.lua("require('pinwords.flash').clear_all()")

  local attr = child.get_screenshot().attr
  local plain = attr[3][5]
  -- "foo" and its line break, the blank line's break, then "bar".
  MiniTest.expect.equality({ attr[1][1] ~= plain, attr[1][4] ~= plain, attr[1][5] }, { true, true, plain })
  MiniTest.expect.equality({ attr[2][1] ~= plain, attr[2][2] }, { true, plain })
  MiniTest.expect.equality({ attr[3][3] ~= plain, attr[3][4] }, { true, plain })
end

T["pinned text spanning lines keeps its word boundaries"] = function()
  set_lines({ "xfoo", "bar", "a foo", "barx", "a foo", "bar z" })
  pin(1, { raw = "foo\nbar" })

  MiniTest.expect.equality(spans(), {
    { 4, 2, 5, "PinWord1" },
    { 4, 5, 5, "eol PinWord1" },
    { 5, 0, 3, "PinWord1" },
  })
end

T["a long line is searched only around what is on screen"] = function()
  local far = 100000
  set_long_line({ 200000, { 10, far, far + 40, 190000 }, "foo" })
  child.wo.wrap = false
  pin(1, { raw = "foo" })
  child.api.nvim_win_set_cursor(0, { 1, far })
  child.cmd("normal! zs")

  MiniTest.expect.equality(spans(), {
    { 0, far, far + 3, "PinWord1" },
    { 0, far + 40, far + 43, "PinWord1" },
  })
end

T["a match crossing the right edge of the screen is still drawn"] = function()
  local width = child.api.nvim_win_get_width(0)
  -- "foo" starts on the last visible column and continues off screen.
  set_long_line({ 50000, { width - 1 }, "foo" })
  child.wo.wrap = false
  pin(1, { raw = "foo" })

  MiniTest.expect.equality(spans(), { { 0, width - 1, width + 2, "PinWord1" } })
end

T["the screen edge is not mistaken for a word boundary"] = function()
  local far = 100000
  -- "xfoo" straddles the left screen edge once scrolled.
  set_long_line({ 200000, { far - 1 }, "xfoo" })
  child.wo.wrap = false
  pin(1, { raw = "foo" })
  child.api.nvim_win_set_cursor(0, { 1, far })
  child.cmd("normal! zs")

  MiniTest.expect.equality(spans(), {})
end

T["a long wrapped line is drawn where smooth scrolling shows it"] = function()
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'top', _G.long_line(...) })", { 100000, { 5, 2000 }, "foo" })
  child.wo.smoothscroll = true
  pin(1, { raw = "foo" })
  child.cmd("normal! 2G")
  child.cmd([[execute "normal! 20\<C-e>"]])
  local skipcol = child.lua_get("vim.fn.winsaveview().skipcol")
  MiniTest.expect.equality(skipcol > 5 and skipcol < 2000, true)

  MiniTest.expect.equality(spans(), { { 1, 2000, 2003, "PinWord1" } })
end

T["cursor word is drawn only in windows that enabled it"] = function()
  set_lines({ "foo bar foo" })
  child.lua("require('pinwords').cword_toggle()")
  local cword_buf = child.api.nvim_get_current_buf()

  MiniTest.expect.equality(spans(), {
    { 0, 0, 3, "PinWordCword" },
    { 0, 8, 11, "PinWordCword" },
  })

  child.cmd("noautocmd new")
  set_lines({ "foo" })
  MiniTest.expect.equality(spans(), {})
  MiniTest.expect.equality(#spans(cword_buf), 2)

  child.cmd("wincmd j")
  child.api.nvim_win_set_cursor(0, { 1, 4 })
  child.lua("require('pinwords').flush_cword_timer()")
  MiniTest.expect.equality(spans(cword_buf), { { 0, 4, 7, "PinWordCword" } })
end

T["flash is drawn with its group and priority until it expires"] = function()
  set_lines({ "foo bar" })
  child.lua("require('pinwords').setup({ flash = { enabled = true, timeout_ms = 60000, priority = 300 } })")
  pin(1, { raw = "foo" })

  local flashes = {}
  for _, span in ipairs(child.lua_get("_G.drawn(nil, true)")) do
    if span[4] == "PinWordFlash" then
      flashes[#flashes + 1] = span
    end
  end
  MiniTest.expect.equality(flashes, { { 0, 0, 3, "PinWordFlash", 300 } })

  child.lua("require('pinwords.flash').clear_all()")
  local pin_priority = child.lua_get("require('pinwords.matcher').PIN_PRIORITY")
  MiniTest.expect.equality(child.lua_get("_G.drawn(nil, true)"), { { 0, 0, 3, "PinWord1", pin_priority } })
end

T["an invalid pattern warns once and draws nothing"] = function()
  set_lines({ "foo" })
  child.lua([[
    _G.notified = {}
    vim.notify = function(msg)
      table.insert(_G.notified, msg)
    end
    require("pinwords.state").set_slot(1, {
      raw = "foo",
      pattern = "\\V\\c\\%[",
      hl_group = "PinWord1",
      whole_word = false,
      case_sensitive = false,
    })
  ]])

  MiniTest.expect.equality(spans(), {})
  MiniTest.expect.equality(spans(), {})
  local notified = child.lua_get("_G.notified")
  MiniTest.expect.equality(#notified, 1)
  MiniTest.expect.equality(notified[1]:find("invalid pattern", 1, true) ~= nil, true)
end

T["nothing is drawn when nothing is pinned"] = function()
  set_lines({ "foo" })
  MiniTest.expect.equality(drawn(), {})
end

T["pinned words change the attributes on screen"] = function()
  set_lines({ "foo bar" })
  pin(1, { raw = "foo" })

  local attr = child.get_screenshot().attr[1]
  MiniTest.expect.equality(attr[1] ~= attr[5], true)
  MiniTest.expect.equality(attr[1], attr[3])
  MiniTest.expect.equality(attr[4], attr[5])
end

return T
