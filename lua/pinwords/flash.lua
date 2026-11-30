local matcher = require("pinwords.matcher")

local M = {}

---@class PinwordsFlashConfig
---@field enabled boolean
---@field timeout_ms integer
---@field hl_group string
---@field priority integer

---@class PinwordsFlashWinState
---@field timer uv.uv_timer_t|nil

---@type PinwordsFlashConfig
local default_config = {
  enabled = true,
  timeout_ms = 120,
  hl_group = "PinWordFlash",
  priority = 250,
}

---@type PinwordsFlashConfig
local config = vim.deepcopy(default_config)

---@type table<integer, PinwordsFlashWinState>
local win_states = {}

---@param timer uv.uv_timer_t|nil
---@return nil
local function stop_timer(timer)
  if not timer then
    return
  end
  pcall(function()
    timer:stop()
  end)
  pcall(function()
    timer:close()
  end)
end

---@param win integer
---@return nil
local function clear_window(win)
  local win_state = win_states[win]
  if type(win_state) ~= "table" then
    return
  end

  matcher.clear_flash(win)
  stop_timer(win_state.timer)
  win_states[win] = nil
end

---@param cfg PinwordsFlashConfig
---@return nil
function M.setup(cfg)
  if type(cfg) ~= "table" then
    cfg = {}
  end
  config = vim.tbl_deep_extend("force", default_config, cfg)
  if not config.enabled then
    M.clear_all()
  end
end

---Briefly highlight `pattern` in `win`.
---@param win integer
---@param pattern string
---@param raw? string pinned text the pattern was built from
---@return nil
function M.flash_pattern(win, pattern, raw)
  if not config.enabled then
    return
  end
  if type(win) ~= "number" or not vim.api.nvim_win_is_valid(win) then
    return
  end
  if type(pattern) ~= "string" or pattern == "" then
    return
  end

  clear_window(win)

  local ok_timer, timer = pcall(vim.uv.new_timer)
  if not ok_timer or not timer then
    return
  end

  matcher.set_flash(win, { group = config.hl_group, pattern = pattern, raw = raw, priority = config.priority })
  win_states[win] = { timer = timer }

  timer:start(
    config.timeout_ms,
    0,
    vim.schedule_wrap(function()
      local win_state = win_states[win]
      if not win_state or win_state.timer ~= timer then
        stop_timer(timer)
        return
      end
      clear_window(win)
    end)
  )
end

---@param win integer
---@return nil
function M.clear_for_window(win)
  clear_window(win)
end

---@return nil
function M.clear_all()
  for win in pairs(win_states) do
    clear_window(win)
  end
end

return M
