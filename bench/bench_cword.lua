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

  -- Time from a cursor move to the cursor word following it, as a user sees it.
  local state = require("pinwords.state")
  local win = vim.api.nvim_get_current_win()
  local latency = h.measure(function()
    local before = state.get_win_state(win).cword.pattern
    col = col == 0 and 11 or 0
    vim.api.nvim_win_set_cursor(0, { 1, col })
    vim.api.nvim_exec_autocmds("CursorMoved", {})
    vim.wait(1000, function()
      return state.get_win_state(win).cword.pattern ~= before
    end, 1)
  end, 20)

  table.insert(results, {
    name = "cword latency after CursorMoved",
    stats = latency,
  })

  pinwords.cword_toggle()
  h.teardown()
  return results
end

return M
