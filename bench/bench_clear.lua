local h = require("bench.bench_helpers")

local M = {}

function M.run()
  local results = {}

  for _, num_slots in ipairs({ 1, 5, 9 }) do
    for _, num_wins in ipairs({ 1, 5, 10 }) do
      h.teardown()
      require("pinwords").setup({ slots = num_slots, flash = { enabled = false } })
      h.create_windows(num_wins)
      local pinwords = require("pinwords")

      -- Re-pin outside the timed region so only the clear itself is measured.
      local stats = h.measure(
        function()
          pinwords.clear_all()
        end,
        30,
        {
          setup = function()
            h.fill_slots(num_slots)
          end,
        }
      )

      table.insert(results, {
        name = string.format("clear_all  slots=%d wins=%d", num_slots, num_wins),
        stats = stats,
      })
    end
  end

  h.teardown()
  return results
end

return M
