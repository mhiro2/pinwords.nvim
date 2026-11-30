local h = require("bench.bench_helpers")

local M = {}

function M.run()
  local results = {}

  h.teardown()
  local pinwords = require("pinwords")
  pinwords.setup({ flash = { enabled = false } })
  h.setup_buffer_with_content()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  pinwords.cword_toggle()

  -- Alternate between two words so every update changes the highlight.
  local col = 0
  local stats = h.measure(function()
    col = col == 0 and 11 or 0
    vim.api.nvim_win_set_cursor(0, { 1, col })
    pinwords.flush_cword_timer()
  end, 200)

  table.insert(results, {
    name = "cword update",
    stats = stats,
  })

  pinwords.cword_toggle()
  h.teardown()
  return results
end

return M
