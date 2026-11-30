local h = require("bench.bench_helpers")

local M = {}

local COLUMNS = 200
local LINES = 60

---Pin every slot through the public API: a few words that occur in the buffer
---and the rest that never do, which is the costly case for highlighting.
---@param present string[]
local function pin_nine(present)
  local pinwords = require("pinwords")
  for i = 1, 9 do
    pinwords.set(i, { raw = present[i] or ("missing" .. i) })
  end
  require("pinwords.state").flush_sync()
end

---@param name string
---@param iterations integer
---@return { name: string, stats: table }
local function bench_redraw(name, iterations)
  local stats = h.measure(function()
    vim.cmd("redraw!")
  end, iterations, { warmup = 2 })
  return { name = name, stats = stats }
end

---Source-like lines of ordinary width.
local function setup_code_buffer()
  local lines = {}
  for i = 1, 5000 do
    lines[i] = ("local value_%d = compute(item, other_thing) -- note about benchword%d here"):format(i, i % 50)
  end
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
end

---Minified JSON: a handful of lines, each hundreds of kilobytes long.
local function setup_long_line_buffer()
  local parts = {}
  for i = 1, 8000 do
    parts[i] = ('{"key%d":"value benchword%d"}'):format(i, i % 50)
  end
  local line = table.concat(parts, ",")
  local lines = {}
  for i = 1, 20 do
    lines[i] = line
  end
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
end

function M.run()
  local results = {}
  local saved_columns, saved_lines = vim.o.columns, vim.o.lines
  vim.o.columns = COLUMNS
  vim.o.lines = LINES

  h.teardown()
  require("pinwords").setup({ flash = { enabled = false } })
  setup_code_buffer()
  h.create_windows(4)
  table.insert(results, bench_redraw("redraw  code wins=4 pins=0", 100))
  pin_nine({ "benchword1", "benchword2" })
  table.insert(results, bench_redraw("redraw  code wins=4 pins=9", 100))

  for _, wrap in ipairs({ true, false }) do
    h.teardown()
    require("pinwords").setup({ flash = { enabled = false } })
    setup_long_line_buffer()
    vim.wo.wrap = wrap
    local label = ("redraw  long lines %s"):format(wrap and "wrap" or "nowrap")
    table.insert(results, bench_redraw(label .. " pins=0", 10))
    pin_nine({})
    table.insert(results, bench_redraw(label .. " pins=9", 10))
  end

  vim.wo.wrap = true
  h.teardown()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {})
  vim.o.columns = saved_columns
  vim.o.lines = saved_lines
  return results
end

return M
