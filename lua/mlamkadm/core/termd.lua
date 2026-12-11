-- Thin client for the termd PTY supervisor.
local M = {}

local function bin()
    local p = vim.fn.exepath("termd")
    if p ~= "" then
        return p
    end
    local fallback = vim.fn.expand("~/.local/bin/termd")
    if vim.fn.executable(fallback) == 1 then
        return fallback
    end
    return "termd"
end

-- Bounded synchronous call: the editor must never hang indefinitely on a
-- wedged daemon. vim.system(...):wait(3000) caps every command at 3s.
local function run(args)
    local ok, obj = pcall(vim.system, args, { text = true })
    if not ok or not obj then
        return ""
    end
    local ok2, res = pcall(function()
        return obj:wait(3000)
    end)
    if not ok2 or not res then
        return ""
    end
    return res.stdout or ""
end

function M.bin()
    return bin()
end

function M.available()
    return vim.fn.executable(bin()) == 1
end

--- Ensure the daemon is running (list auto-starts it).
function M.start()
    if not M.available() then
        return false
    end
    run({ bin(), "list" })
    return true
end

--- name -> { pid, alive, size, fg }
function M.live_sessions()
    local out = run({ bin(), "list" })
    local map = {}
    for line in out:gmatch("[^\r\n]+") do
        if line:sub(1, 2) == "S\t" then
            local name, pid, alive, size, fg = line:match("^S\t([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t(.*)$")
            if name then
                map[name] = {
                    pid = tonumber(pid),
                    alive = alive == "1",
                    size = size,
                    fg = fg,
                }
            end
        end
    end
    return map
end

function M.create(name, cwd, command, rows, cols)
    return run({
        bin(),
        "create",
        name,
        cwd,
        command or "",
        tostring(rows or 24),
        tostring(cols or 80),
    })
end

function M.kill(name)
    if not name then
        return
    end
    run({ bin(), "kill", name })
end

function M.restore(prefix)
    local args = { bin(), "restore" }
    if prefix and prefix ~= "" then
        table.insert(args, prefix)
    end
    return run(args)
end

function M.snapshot()
    return run({ bin(), "snapshot" })
end

--- Raw log tail for a session (bytes), as recorded by the daemon.
--- Empty string when the session/log is unavailable (e.g. old daemon
--- without the HISTORY command).
function M.history(name, bytes)
    if not name then
        return ""
    end
    return run({ bin(), "history", name, tostring(bytes or 1048576) })
end

function M.attach_cmd(name)
    return { bin(), "attach", name }
end

return M
