local h = require("bench.bench_helpers")

local M = {}

function M.run()
  local results = {}

  -- Pinning only asks for a redraw, so it should not grow with windows.
  for _, num_wins in ipairs({ 1, 5, 10, 20 }) do
    h.teardown()
    require("pinwords").setup({ flash = { enabled = false } })
    h.create_windows(num_wins)
    local pinwords = require("pinwords")

    local stats = h.measure(function()
      pinwords.set(1, { raw = "test" })
    end, 100)

    table.insert(results, {
      name = string.format("set slot  wins=%d", num_wins),
      stats = stats,
    })
  end

  h.teardown()
  return results
end

return M
