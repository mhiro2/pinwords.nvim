local h = require("bench.bench_helpers")

local M = {}

local FILES = 500

---Create the files the results point at, so quickfix resolves real paths.
---@param root string
---@return string[] paths
local function create_files(root)
  local paths = {}
  for i = 1, FILES do
    local dir = ("%s/dir%d"):format(root, i % 50)
    vim.fn.mkdir(dir, "p")
    paths[i] = ("%s/file%d.lua"):format(dir, i)
    vim.fn.writefile({ "local token = value" }, paths[i])
  end
  return paths
end

---`rg --vimgrep --null` output with `count` results spread evenly over `paths`.
---@param paths string[]
---@param count integer
---@return string
local function rg_output(paths, count)
  local per_file = count / #paths
  local lines = {}
  for _, path in ipairs(paths) do
    for lnum = 1, per_file do
      lines[#lines + 1] = ("%s\0%d:7:local token = value"):format(path, lnum)
    end
  end
  return table.concat(lines, "\n") .. "\n"
end

---Time turning ripgrep's output into an open quickfix list; the search itself
---is stubbed out.
function M.run()
  local results = {}
  -- Resolved, as the directory a search runs in is.
  local root = vim.fn.resolve(vim.fn.tempname())
  local paths = create_files(root)
  local grep = require("pinwords.grep")

  h.teardown()
  local pinwords = require("pinwords")
  pinwords.setup({ flash = { enabled = false } })
  pinwords.set(1, { raw = "token" })
  local slots = pinwords.list()

  local orig = { executable = vim.fn.executable, system = vim.system, schedule = vim.schedule }
  for _, count in ipairs({ 1000, 20000 }) do
    local stdout = rg_output(paths, count)
    vim.fn.executable = function()
      return 1
    end
    vim.system = function(_, _, on_exit)
      on_exit({ code = 0, stdout = stdout, stderr = "" })
    end
    vim.schedule = function(cb)
      cb()
    end

    local ok, stats = pcall(h.measure, function()
      grep._fallback_grep(slots)
    end, 5, { warmup = 1 })

    vim.fn.executable, vim.system, vim.schedule = orig.executable, orig.system, orig.schedule
    vim.cmd("cclose")
    assert(ok, stats)
    table.insert(results, { name = ("grep results to quickfix n=%d"):format(count), stats = stats })
  end

  vim.fn.setqflist({}, "f")
  vim.fn.delete(root, "rf")
  h.teardown()
  return results
end

return M
