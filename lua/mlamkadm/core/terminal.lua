-- /lua/mlamkadm/core/terminal.lua
-- Terminal Management System — NATIVE Neovim terminals, no tmux.
--
-- Contract:
--   * One terminal INSTANCE per registry entry = one Neovim terminal buffer
--     running the command directly (termopen). Hiding the float closes the
--     WINDOW only: the buffer and the process keep running for the lifetime
--     of this Neovim session.
--   * Because the buffer is a genuine terminal buffer, normal mode behaves
--     like any other buffer: hjkl / w / b / gg / G / <C-d> / <C-u> scroll,
--     visual mode + yank + search all work. Terminal-mode input is one
--     <C-Esc> away.
--   * Singleton by key: one lazygit instance per project, forever.
--   * <C-t> strict toggle of the LAST-ACTIVE terminal (never cycles);
--     <C-j>/<C-k> cycle live terminals; <C-d> kills current then pulls up
--     the next live one (wrapping); <C-n>/<leader>tn spawn a NEW instance.
--   * Workspaces are named GROUPS of instances. The group float displays the
--     active member; its winbar dots + <C-j>/<C-k> cycle members.
--   * Persistence: recipes (cmd + cwd) are journaled. On restart the
--     registry is rebuilt and instances spawn lazily — processes are not
--     daemons, by design.

local W = require("mlamkadm.core.workspace")

local M = {}

-- ----------------------------------------------------------------------------
-- Configuration
-- ----------------------------------------------------------------------------
local config = {
    -- No border: the popup is a clean rectangle with a winbar (top status bar)
    -- instead of a titled outline.
    border = "none",
    width = 0.9,
    height = 0.85,
    title = "Terminal",
    bar_hl = "TerminalBar",
    close_key = "<C-t>",
    winblend = 0,
    zindex = 50,
    scrollback = 100000,
    -- Lines of scrollback snapshotted to disk on save/exit and replayed above
    -- a restored shell (history that survives an editor restart).
    history_lines = 2000,
    -- Reboot durability: journal + scrollback + foreground command snapshot
    -- interval. A hard shutdown loses at most this window (no VimLeavePre).
    persist_ms = 5000,
    -- Grace (ms) between SIGTERM and SIGKILL when a terminal is killed.
    kill_grace_ms = 100,
}

-- ----------------------------------------------------------------------------
-- State
-- ----------------------------------------------------------------------------
-- Terminal registry:
--   { id, key, cmd, recipe, cwd, ws, buf, win, pid, opts, open, dead, killing }
local terminals = {}
local next_id = 1
local last_active_id = nil
local persist_timer = nil

-- Workspace group views: ws_views[name] = { win, active_id }
local ws_views = {}

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------
local function trim(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function buf_valid(buf)
    return buf and vim.api.nvim_buf_is_valid(buf)
end

local function win_valid(win)
    return win and vim.api.nvim_win_is_valid(win)
end

--- Is this tracked terminal's process actually live?
local function is_alive(term)
    if not term or term.dead then
        return false
    end
    if not buf_valid(term.buf) or vim.bo[term.buf].buftype ~= "terminal" then
        return false
    end
    local chan = vim.b[term.buf].terminal_job_id
    if not chan or chan <= 0 then
        return false
    end
    local ok, info = pcall(vim.api.nvim_get_chan_info, chan)
    if not ok or not info then
        return false
    end
    return info.pty ~= nil and info.pty ~= ""
end

local function get_term_by_key(key)
    for _, term in pairs(terminals) do
        if term.key == key then
            return term
        end
    end
    return nil
end

--- Is this command a plain interactive shell? Shells are NOT singletons by
--- command: each is its own instance with a stable, readable shell-N key.
local function is_shell_cmd(cmd)
    if not cmd or cmd == "" then
        return false
    end
    if cmd == vim.o.shell then
        return true
    end
    local base = cmd:match("^(%S+)$")
    if not base then
        return false
    end
    base = base:match("([^/]+)$") or base
    return base == "zsh" or base == "bash" or base == "sh" or base == "fish" or base == "ksh"
end

local function next_shell_key()
    local used = {}
    for _, t in pairs(terminals) do
        local n = t.key and t.key:match("^shell%-(%d+)$")
        if n then
            used[tonumber(n)] = true
        end
    end
    local i = 1
    while used[i] do
        i = i + 1
    end
    return "shell-" .. i
end

local function newest_shell_term()
    local best = nil
    for _, t in pairs(terminals) do
        if t.key and t.key:match("^shell%-(%d+)$") and (not best or t.id > best.id) then
            best = t
        end
    end
    return best
end

local function get_term_by_cmd(cmd)
    for _, term in pairs(terminals) do
        if term.cmd == cmd then
            return term
        end
    end
    return nil
end

local function visible_id()
    for id, term in pairs(terminals) do
        if win_valid(term.win) then
            return id
        end
    end
    return nil
end

local function alive_ids(scope)
    local ids = {}
    for id, term in pairs(terminals) do
        local in_scope = true
        if scope == "global" then
            in_scope = term.ws == nil
        end
        if in_scope and is_alive(term) then
            table.insert(ids, id)
        end
    end
    table.sort(ids)
    return ids
end

--- Every registered instance id in scope (alive or not). Navigation MUST use
--- this: restored-but-not-yet-spawned terminals are dead by definition, and
--- filtering them by liveness made them unreachable (they never spawn).
local function registered_ids(scope)
    local ids = {}
    for id, term in pairs(terminals) do
        local in_scope = true
        if scope == "global" then
            in_scope = term.ws == nil
        end
        if in_scope then
            table.insert(ids, id)
        end
    end
    table.sort(ids)
    return ids
end

local function index_of(ids, id)
    for i, v in ipairs(ids) do
        if v == id then
            return i
        end
    end
    return nil
end

--- Terms belonging to a workspace, sorted by registry id.
function M.workspace_terms(name)
    local out = {}
    local view = ws_views[name]
    for id, term in pairs(terminals) do
        if term.ws == name then
            table.insert(out, {
                id = id,
                name = term.key,
                cmd = term.cmd,
                cwd = term.cwd,
                recipe = term.recipe,
                open = term.open,
                dead = term.dead == true,
                active = view and view.active_id == id or false,
            })
        end
    end
    table.sort(out, function(a, b)
        return a.id < b.id
    end)
    return out
end

--- Distinct workspace names present in the live registry.
function M.workspace_names()
    local seen, out = {}, {}
    for _, term in pairs(terminals) do
        if term.ws and not seen[term.ws] then
            seen[term.ws] = true
            table.insert(out, term.ws)
        end
    end
    table.sort(out)
    return out
end

function M.find_by_key(key)
    return get_term_by_key(key)
end

-- ----------------------------------------------------------------------------
-- Winbar (dots: one per live terminal in scope, active highlighted)
-- ----------------------------------------------------------------------------
local function render_bar(term, active_id)
    local ids = {}
    for id, t in pairs(terminals) do
        if (term.ws and t.ws == term.ws) or (not term.ws and not t.ws) then
            table.insert(ids, id)
        end
    end
    table.sort(ids)
    active_id = active_id or (term and term.id)

    local bar = ""
    for i, id in ipairs(ids) do
        local active = (id == active_id)
        local hl = active and "TerminalBarActive" or "TerminalBarInactive"
        local dot = active and "●" or "○"
        bar = bar .. string.format("%%#%s#%s", hl, dot)
        if i < #ids then
            bar = bar .. " "
        end
    end
    if bar == "" then
        bar = term._bar_title or config.title
    end
    return string.format("%%#%s#  %s  %%*", config.bar_hl, bar)
end

local function refresh_bars()
    for _, t in pairs(terminals) do
        if win_valid(t.win) then
            vim.wo[t.win].winbar = render_bar(t)
        end
    end
    for name, view in pairs(ws_views) do
        if win_valid(view.win) then
            local active = view.active_id and terminals[view.active_id]
            local scope = active or { ws = name, _bar_title = "Workspace: " .. name }
            vim.wo[view.win].winbar = render_bar(scope, view.active_id)
        end
    end
end

-- ----------------------------------------------------------------------------
-- Spawn / teardown
-- ----------------------------------------------------------------------------
local on_term_exit
--- Process group id of a pid (0 when unknown).
local function pgid_of(pid)
    if not pid or pid <= 0 then
        return nil
    end
    local out = vim.fn.system({ "ps", "-o", "pgid=", "-p", tostring(pid) })
    local n = tonumber(trim(out))
    return (n and n > 0) and n or nil
end

--- argv of a process from /proc, shell-escaped into one command line.
local function proc_cmdline(pid)
    local f = io.open("/proc/" .. tostring(pid) .. "/cmdline", "rb")
    if not f then
        return nil
    end
    local data = f:read("*a") or ""
    f:close()
    local parts = {}
    for token in data:gmatch("([^%z]+)") do
        table.insert(parts, vim.fn.shellescape(token))
    end
    if #parts == 0 then
        return nil
    end
    return table.concat(parts, " ")
end

--- The foreground command running inside a terminal (nil when the shell
--- itself is in the foreground). This is what makes "I launched lazygit/pi/
--- make inside the shell" survive a reboot: the foreground process group is
--- captured, not just the command the instance was created with.
local function foreground_cmd(term)
    if not term.pid or term.pid <= 0 then
        return nil
    end
    local shell_pgid = pgid_of(term.pid)
    local out = vim.fn.system({ "ps", "-o", "tpgid=", "-p", tostring(term.pid) })
    local tpgid = tonumber(trim(out))
    if not shell_pgid or not tpgid or tpgid <= 0 or tpgid == shell_pgid then
        return nil
    end
    -- pgrep -g selects by process GROUP id; ps -g is session id (the bug).
    local pids = vim.fn.system({ "pgrep", "-g", tostring(tpgid) })
    for line in (pids or ""):gmatch("[^\r\n]+") do
        local pid = tonumber(trim(line))
        if pid and pid > 0 then
            local cmd = proc_cmdline(pid)
            if cmd and cmd ~= "" then
                return cmd
            end
        end
    end
    return nil
end

local function spawn(term)
    if buf_valid(term.buf) then
        pcall(vim.api.nvim_buf_delete, term.buf, { force = true })
    end
    term.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[term.buf].bufhidden = "hide"
    vim.bo[term.buf].swapfile = false
    pcall(function()
        vim.bo[term.buf].scrollback = config.scrollback
    end)

    local cwd = term.cwd
    if not cwd or cwd == "" or vim.fn.isdirectory(cwd) == 0 then
        cwd = vim.fn.getcwd()
    end

    local cmd = term.cmd or vim.o.shell
    local restore_recipe = term.pending_recipe
    term.pending_recipe = nil
    local argv
    if is_shell_cmd(cmd) then
        -- Restore policy for a shell instance:
        --   * if a foreground command (TUI) was captured, re-run it and drop
        --     back into an interactive shell when it exits;
        --   * otherwise replay the on-disk scrollback above a fresh shell.
        local pre = {}
        local candidate = W.history_path(cwd, term.key)
        if restore_recipe and not is_shell_cmd(restore_recipe) then
            table.insert(pre, restore_recipe)
            -- The TUI repaints the screen; replaying history would only flash.
        elseif vim.fn.filereadable(candidate) == 1 and vim.fn.getfsize(candidate) > 0 then
            local q = vim.fn.shellescape(candidate)
            table.insert(pre, "if [ -s " .. q .. " ]; then cat " .. q .. "; rm -f " .. q .. "; fi")
        end
        if #pre > 0 then
            argv = {
                "sh",
                "-c",
                table.concat(pre, "; ") .. "; exec " .. vim.fn.shellescape(cmd) .. " -i",
            }
        else
            argv = { cmd }
        end
    else
        -- Non-interactive command: run through the login shell so the user's
        -- PATH/aliases/env match what a terminal would see, then exit.
        argv = { vim.o.shell, "-lc", cmd }
    end

    term.dead = false
    -- Generation guard: a respawn must ignore on_exit from the previous job.
    -- A stale callback used to close the NEW float right after it appeared.
    term.gen = (term.gen or 0) + 1
    local gen = term.gen
    local ok, job = pcall(vim.api.nvim_buf_call, term.buf, function()
        return vim.fn.termopen(argv, {
            cwd = cwd,
            on_exit = function(_, code)
                vim.schedule(function()
                    on_term_exit(term.id, gen, code)
                end)
            end,
        })
    end)
    if not ok or not job or job <= 0 then
        vim.notify("failed to start terminal '" .. tostring(term.key) .. "'", vim.log.levels.ERROR)
        term.dead = true
        return false
    end
    term.pid = vim.fn.jobpid(job)
    term.job = job
    term.open = false
    term.cwd = cwd
    -- Identify native terminals to the rest of the config (title/statusline).
    vim.b[term.buf].mlamkadm_term_key = term.key
    vim.b[term.buf].mlamkadm_term_ws = term.ws

    -- Buffer-local maps. <C-d> is DELETE (global map); scrolling uses the
    -- native <C-f>/<C-b> and j/k so the kill key is never shadowed again.
    local map = { noremap = true, silent = true, buffer = term.buf }
    vim.keymap.set("t", config.close_key, function()
        M.toggle(term.id)
    end, { noremap = true, silent = true, buffer = term.buf, desc = "Hide terminal" })
    -- Terminal-MODE bindings. Opening a terminal starts in insert mode, so a
    -- normal-mode-only <C-n>/<C-j> map is unreachable exactly when the user
    -- wants it (typed into the shell instead). <C-d> stays with the shell
    -- (EOF/logout): hijacking it would make exiting a shell impossible.
    vim.keymap.set("t", "<C-n>", function()
        M.new_term(vim.o.shell, {})
    end, { noremap = true, silent = true, buffer = term.buf, desc = "New terminal instance" })
    vim.keymap.set("t", "<C-j>", function()
        M.cycle_next()
    end, { noremap = true, silent = true, buffer = term.buf, desc = "Next terminal" })
    vim.keymap.set("t", "<C-k>", function()
        M.cycle_prev()
    end, { noremap = true, silent = true, buffer = term.buf, desc = "Previous terminal" })
    -- Delete from terminal mode too. The shell loses C-d EOF; use the exit
    -- command or C-Esc then C-d. The kill key must work while focused.
    vim.keymap.set("t", "<C-d>", function()
        M.kill_current()
    end, { noremap = true, silent = true, buffer = term.buf, desc = "Kill terminal" })
    vim.keymap.set("t", "<C-Esc>", function()
        -- Leave terminal mode via raw control bytes so
        -- this file stays escape-sequence free.
        vim.api.nvim_feedkeys(string.char(28) .. string.char(14), "n", false)
    end, { noremap = true, silent = true, buffer = term.buf, desc = "Terminal normal mode" })
    return true
end

--- Kill the terminal's whole process tree (SIGTERM -> grace -> SIGKILL),
--- then tear down the buffer. Never kills Neovim's own process group.
local function kill_process(term)
    local pid = term.pid
    if pid and pid > 0 then
        local pgid = tonumber(trim(vim.fn.system({ "ps", "-o", "pgid=", "-p", tostring(pid) })))
        local own = tonumber(trim(vim.fn.system({ "ps", "-o", "pgid=", "-p", tostring(vim.fn.getpid()) })))
        if pgid and pgid > 0 and pgid ~= own then
            vim.fn.system({ "kill", "-TERM", "-" .. pgid })
            local deadline = vim.uv.now() + config.kill_grace_ms
            while vim.uv.now() < deadline do
                vim.fn.system({ "kill", "-0", "-" .. pgid })
                if vim.v.shell_error ~= 0 then
                    break
                end
                vim.wait(10)
            end
            vim.fn.system({ "kill", "-0", "-" .. pgid })
            if vim.v.shell_error == 0 then
                vim.fn.system({ "kill", "-KILL", "-" .. pgid })
            end
        else
            -- Same process group as Neovim: only stop the job's own pty.
            if term.buf and buf_valid(term.buf) then
                local chan = vim.b[term.buf].terminal_job_id
                if chan and chan > 0 then
                    pcall(vim.fn.jobstop, chan)
                end
            end
        end
    elseif term.buf and buf_valid(term.buf) then
        local chan = vim.b[term.buf].terminal_job_id
        if chan and chan > 0 then
            pcall(vim.fn.jobstop, chan)
        end
    end
    term.pid = nil
    term.job = nil
end

on_term_exit = function(id, gen, code)
    local term = terminals[id]
    if not term or term.killing then
        return
    end
    -- Ignore a callback from a job that has already been replaced.
    if gen and term.gen ~= gen then
        return
    end
    term.last_exit = code
    -- The process ended on its own (e.g. lazygit quit). Keep the registry
    -- entry + buffer so its output stays readable; the next toggle respawns.
    term.dead = true
    if win_valid(term.win) then
        pcall(vim.api.nvim_win_close, term.win, false)
        term.win = nil
    end
    term.open = false
    -- Workspace view showing this terminal: fall back to the next live one,
    -- or close the view.
    for name, view in pairs(ws_views) do
        if view.active_id == id then
            local next_id = nil
            for other_id, other in pairs(terminals) do
                if other.ws == name and other_id ~= id and is_alive(other) then
                    next_id = other_id
                    break
                end
            end
            view.active_id = next_id
            if next_id and win_valid(view.win) then
                vim.api.nvim_win_set_buf(view.win, terminals[next_id].buf)
            elseif win_valid(view.win) then
                pcall(vim.api.nvim_win_close, view.win, false)
                view.win = nil
            end
        end
    end
    refresh_bars()
end

-- ----------------------------------------------------------------------------
-- Float machinery
-- ----------------------------------------------------------------------------
local function create_geometry(width_ratio, height_ratio, position)
    local screen_width = vim.o.columns
    local screen_height = vim.o.lines
    local width = math.floor(screen_width * (width_ratio or config.width))
    local height = math.floor(screen_height * (height_ratio or config.height))
    local row = math.floor((screen_height - height) / 2)
    local col = math.floor((screen_width - width) / 2)

    if position == "right" then
        col = screen_width - width - 2
    elseif position == "left" then
        col = 2
    end

    return {
        relative = "editor",
        width = width,
        height = height,
        row = row,
        col = col,
        border = config.border,
        style = "minimal",
        zindex = config.zindex,
    }
end

local function create_float(term)
    local title = term.opts.title or config.title
    if title == config.title and term.cmd then
        local cmd_name = term.cmd:match("^(%S+)") or term.cmd
        title = cmd_name:gsub("^%l", string.upper) .. " (" .. term.id .. ")"
    end
    term._bar_title = title
    return create_geometry(term.opts.width, term.opts.height, term.opts.position)
end

local function hide_term_window(term)
    if win_valid(term.win) then
        pcall(vim.api.nvim_win_close, term.win, false)
    end
    term.win = nil
    term.open = false
end

local function show_term_float(term, stay_normal)
    if not is_alive(term) then
        if not spawn(term) then
            return false
        end
    end
    term.win = vim.api.nvim_open_win(term.buf, true, create_float(term))
    vim.api.nvim_win_set_option(term.win, "winblend", config.winblend)
    term.open = true
    last_active_id = term.id
    refresh_bars()
    if not stay_normal then
        vim.cmd("startinsert")
    end
    return true
end

-- ----------------------------------------------------------------------------
-- Core terminal management
-- ----------------------------------------------------------------------------
function M.create_term(cmd, opts)
    opts = opts or {}
    local id = next_id
    next_id = next_id + 1

    local key = opts.key
    if not key then
        key = is_shell_cmd(cmd) and next_shell_key() or W._safe_window_name(cmd or "term")
    end
    if opts.unique and not key:match("^shell%-(%d+)$") then
        key = key .. "-" .. id
    end

    local term = {
        id = id,
        key = key,
        cmd = cmd or vim.o.shell,
        recipe = opts.recipe or cmd or vim.o.shell,
        cwd = opts.cwd,
        ws = opts.ws,
        opts = opts,
        buf = nil,
        win = nil,
        open = false,
        dead = true,
    }
    terminals[id] = term
    return term
end

--- Toggle a terminal: visible -> hide (window only; process keeps running);
--- hidden -> show the same buffer, respawning only if the process ended.
function M.toggle(id_or_cmd, opts, stay_normal)
    local term
    opts = opts or {}

    if type(id_or_cmd) == "number" then
        term = terminals[id_or_cmd]
    else
        if opts.key then
            term = get_term_by_key(opts.key)
        elseif is_shell_cmd(id_or_cmd) then
            term = newest_shell_term()
        else
            term = get_term_by_key(W._safe_window_name(id_or_cmd)) or get_term_by_cmd(id_or_cmd)
        end
        if not term then
            term = M.create_term(id_or_cmd, opts)
        end
    end

    if not term then
        return
    end
    if opts.position then
        term.opts.position = opts.position
    end

    -- Workspace member: toggle through its group view (one float per group).
    if term.ws then
        if ws_views[term.ws] and win_valid(ws_views[term.ws].win) then
            local view = ws_views[term.ws]
            if view.active_id == term.id then
                hide_ws_float(term.ws)
                last_active_id = term.id
                return
            end
        end
        last_active_id = term.id
        show_ws_float(term.ws, { active_id = term.id, stay_normal = stay_normal })
        return
    end

    if win_valid(term.win) then
        if term.win == vim.api.nvim_get_current_win() then
            hide_term_window(term)
        else
            vim.api.nvim_set_current_win(term.win)
            if not stay_normal then
                vim.cmd("startinsert")
            end
        end
        last_active_id = term.id
        return
    end

    last_active_id = term.id
    show_term_float(term, stay_normal)
end

function M.toggle_popup(cmd, position, opts)
    opts = opts or {}
    if position then
        opts.position = position
    end
    M.toggle(cmd, opts)
end

--- Create a fresh terminal instance (no singleton) and open it.
function M.new_term(cmd, opts)
    opts = opts or {}
    local term = M.create_term(cmd or vim.o.shell, vim.tbl_deep_extend("force", { unique = true }, opts))
    for _, t in pairs(terminals) do
        if t ~= term and win_valid(t.win) then
            hide_term_window(t)
        end
    end
    for name in pairs(ws_views) do
        hide_ws_float(name)
    end
    M.toggle(term.id, nil, false)
    return term
end

--- <C-t>: strict toggle of the LAST-ACTIVE terminal.
function M.toggle_last_active()
    local cur_win = vim.api.nvim_get_current_win()

    -- Workspace view: hide only when it is the focused window; otherwise
    -- raise it (a visible float that is not focused must be summoned, not
    -- hidden — that is the "C-t does nothing" case).
    local ws_name = visible_ws()
    if ws_name then
        local view = ws_views[ws_name]
        if win_valid(view.win) then
            if view.win == cur_win then
                hide_ws_float(ws_name)
            else
                vim.api.nvim_set_current_win(view.win)
                vim.cmd("startinsert")
            end
            return
        end
    end

    local visible = visible_id()
    if visible then
        local term = terminals[visible]
        if term and win_valid(term.win) then
            if term.win == cur_win then
                hide_term_window(term)
                last_active_id = visible
            else
                vim.api.nvim_set_current_win(term.win)
                vim.cmd("startinsert")
                last_active_id = visible
            end
            return
        end
    end

    if last_active_id and terminals[last_active_id] then
        M.toggle(last_active_id)
        return
    end

    -- Any registered instance (including workspace members): a session that
    -- only has workspace terminals must still be reachable from C-t.
    local ids = registered_ids(nil)
    if #ids > 0 then
        M.toggle(ids[1])
        return
    end

    M.open_primary()
end

--- <leader>tz: strict toggle of the project's PRIMARY terminal.
function M.open_primary()
    local term = get_term_by_key("primary")
    if not term then
        term = M.create_term(vim.o.shell, { key = "primary", title = "Terminal" })
    end

    if win_valid(term.win) then
        hide_term_window(term)
        last_active_id = term.id
        return
    end

    for _, t in pairs(terminals) do
        if t ~= term and win_valid(t.win) then
            hide_term_window(t)
        end
    end
    for name in pairs(ws_views) do
        hide_ws_float(name)
    end
    M.toggle(term.id)
end

local function cycle_registry(dir)
    local cur = visible_id()
    if not cur then
        local ws_name = visible_ws()
        if ws_name then
            return M.cycle_workspace(ws_name, dir)
        end
        -- No popup yet: bring up the last-active (or first registered)
        -- instance instead of silently doing nothing.
        local ids = registered_ids(nil)
        if #ids == 0 then
            return
        end
        local target = last_active_id
        if not target or not terminals[target] then
            target = ids[1]
        end
        return M.toggle(target, nil, false)
    end

    local ids = registered_ids("global")
    local n = #ids
    if n < 2 then
        return
    end
    local cur_idx = index_of(ids, cur)
    if not cur_idx then
        return
    end
    local target
    if dir == "prev" then
        target = ids[((cur_idx - 2) % n) + 1]
    else
        target = ids[(cur_idx % n) + 1]
    end
    if not terminals[target] then
        return
    end
    hide_term_window(terminals[cur])
    M.toggle(target, nil, false)
end

function M.cycle_next()
    return cycle_registry("next")
end

function M.cycle_prev()
    return cycle_registry("prev")
end

function M.kill_term(id)
    local term = terminals[id]
    if not term then
        return
    end

    term.killing = true
    term.gen = (term.gen or 0) + 1
    hide_term_window(term)
    for _, view in pairs(ws_views) do
        if view.active_id == id then
            view.active_id = nil
        end
    end
    kill_process(term)
    if buf_valid(term.buf) then
        pcall(vim.api.nvim_buf_delete, term.buf, { force = true })
    end
    term.buf = nil
    terminals[id] = nil
    W.remove_terminal(term.key)
    refresh_bars()
    if last_active_id == id then
        last_active_id = nil
    end
end

function M.kill_current()
    local ws_name = visible_ws()
    if ws_name then
        M.kill_ws_window(ws_name)
        return
    end

    local target = visible_id() or last_active_id
    if not target or not terminals[target] then
        vim.notify("No terminal to kill", vim.log.levels.INFO)
        return
    end

    local ids = registered_ids("global")
    local n = #ids
    local next_target = nil
    local t_idx = index_of(ids, target)
    if t_idx and n > 1 then
        next_target = ids[(t_idx % n) + 1]
    elseif n > 1 then
        next_target = ids[1]
    end

    M.kill_term(target)
    if next_target and terminals[next_target] then
        M.toggle(next_target, nil, false)
    end
end

function M.list_terminals()
    local list = {}
    for id, term in pairs(terminals) do
        table.insert(list, {
            id = id,
            key = term.key,
            cmd = term.cmd,
            cwd = term.cwd,
            ws = term.ws,
            open = term.open,
            alive = is_alive(term),
            name = "Term " .. id .. ": " .. term.cmd,
        })
    end
    table.sort(list, function(a, b)
        return a.id < b.id
    end)
    return list
end

function M.switch_terminal()
    local terms = M.list_terminals()
    if #terms == 0 then
        vim.notify("No active terminals", vim.log.levels.INFO)
        return
    end

    W.portrait_picker("Switch Terminal", terms, function(entry)
        local badges = (entry.open and "[*] " or "[ ] ") .. (entry.alive and "" or "(dead) ")
        return {
            value = entry,
            display = badges .. entry.name .. (entry.ws and ("  @" .. entry.ws) or ""),
            ordinal = entry.name,
        }
    end, function(term)
        M.toggle(term.id)
    end)
end

-- ----------------------------------------------------------------------------
-- Workspace group views
-- ----------------------------------------------------------------------------
function visible_ws()
    for name, view in pairs(ws_views) do
        if win_valid(view.win) then
            return name
        end
    end
    return nil
end

function hide_ws_float(name)
    local view = ws_views[name]
    if not view then
        return
    end
    if win_valid(view.win) then
        pcall(vim.api.nvim_win_close, view.win, false)
    end
    view.win = nil
end

--- Show/focus the group float for a workspace, spawning the group's shell if
--- the group is empty. opts.active_id picks the member to display.
function show_ws_float(name, opts)
    opts = opts or {}
    W.ensure(name)

    local view = ws_views[name]
    if not view then
        view = { win = nil, active_id = nil }
        ws_views[name] = view
    end

    local terms = M.workspace_terms(name)
    if #terms == 0 then
        local term = M.create_term(vim.o.shell, { key = "main", ws = name })
        view.active_id = term.id
        terms = M.workspace_terms(name)
    else
        local target = opts.active_id or view.active_id
        if not target or not terminals[target] or terminals[target].ws ~= name then
            target = terms[1].id
        end
        view.active_id = target
    end

    local term = terminals[view.active_id]
    if not term then
        return
    end
    if not is_alive(term) then
        if not spawn(term) then
            return
        end
    end

    if win_valid(view.win) then
        vim.api.nvim_set_current_win(view.win)
        vim.api.nvim_win_set_buf(view.win, term.buf)
    else
        local geo = create_geometry(term.opts.width, term.opts.height, term.opts.position)
        view.win = vim.api.nvim_open_win(term.buf, true, geo)
        vim.api.nvim_win_set_option(view.win, "winblend", config.winblend)
    end
    term.open = true
    last_active_id = term.id
    refresh_bars()
    if not opts.stay_normal then
        vim.cmd("startinsert")
    end
end

--- Cycle the group's active member. Returns true when it cycled.
function M.cycle_workspace(name, dir)
    local terms = M.workspace_terms(name)
    local n = #terms
    if n < 2 then
        return false
    end
    local view = ws_views[name]
    local cur_idx = nil
    for i, t in ipairs(terms) do
        if view and t.id == view.active_id then
            cur_idx = i
            break
        end
    end
    cur_idx = cur_idx or 1
    local target_idx
    if dir == "prev" then
        target_idx = ((cur_idx - 2) % n) + 1
    else
        target_idx = (cur_idx % n) + 1
    end
    local target = terms[target_idx].id
    if view and win_valid(view.win) then
        view.active_id = target
        local term = terminals[target]
        if not is_alive(term) then
            spawn(term)
        end
        vim.api.nvim_win_set_buf(view.win, term.buf)
        refresh_bars()
        last_active_id = target
        vim.cmd("startinsert")
    else
        show_ws_float(name, { active_id = target, stay_normal = true })
    end
    return true
end

function M.open_workspace(name)
    W.set_active(name)
    show_ws_float(name, {})
end

function M.switch_workspace()
    W.pick_workspace(function(name)
        M.open_workspace(name)
    end)
end

function M.new_workspace()
    vim.ui.input({ prompt = "New workspace name: " }, function(input)
        input = trim(input or "")
        if input == "" then
            return
        end
        W.ensure(input)
        M.open_workspace(input)
        vim.notify("Workspace '" .. input .. "' created. Link it to this project with <leader>tL", vim.log.levels.INFO)
    end)
end

function M.kill_workspace()
    W.pick_workspace(function(name)
        local n = #W.windows(name)
        vim.ui.select({ "Kill '" .. name .. "' (" .. n .. " terminals)", "Cancel" }, {
            prompt = "Kill workspace and every terminal process in it.",
        }, function(choice)
            if not choice or choice == "Cancel" or not vim.startswith(choice, "Kill") then
                return
            end
            hide_ws_float(name)
            local swept = W.remove(name)
            vim.notify(
                string.format("Workspace '%s' killed (%d process(es) terminated)", name, swept),
                vim.log.levels.INFO
            )
            refresh_bars()
        end)
    end)
end

function M.cycle_ws_windows(dir)
    local name = visible_ws()
    if not name then
        return
    end
    if M.cycle_workspace(name, dir) then
        refresh_bars()
    end
end

--- Add a terminal to a workspace. This is how a workspace becomes a group.
function M.new_ws_window(ws_name, cmd)
    if not ws_name or ws_name == "" then
        ws_name = visible_ws() or W.active_name()
    end
    local r = M.open_in_workspace(ws_name, cmd or vim.o.shell, { once = true })
    if not r then
        vim.notify("failed to add terminal to workspace '" .. tostring(ws_name) .. "'", vim.log.levels.ERROR)
        return nil
    end
    if visible_ws() == ws_name then
        show_ws_float(ws_name, { active_id = r.id })
    end
    refresh_bars()
    return r.name
end

function M.new_ws_window_prompt()
    local ws_name = visible_ws() or W.active_name()
    vim.ui.input({ prompt = "Command for new terminal in '" .. ws_name .. "' (empty = shell): " }, function(input)
        input = trim(input or "")
        M.new_ws_window(ws_name, input ~= "" and input or vim.o.shell)
    end)
end

function M.kill_ws_window(name)
    local view = ws_views[name]
    local target = view and view.active_id
    if not target then
        local terms = M.workspace_terms(name)
        if #terms == 0 then
            vim.notify("No workspace terminal to kill", vim.log.levels.INFO)
            return
        end
        target = terms[1].id
    end
    local terms = M.workspace_terms(name)
    local next_target = nil
    for _, t in ipairs(terms) do
        if t.id ~= target then
            next_target = t.id
            break
        end
    end
    M.kill_term(target)
    if next_target and terminals[next_target] and win_valid(view and view.win) then
        view.active_id = next_target
        vim.api.nvim_win_set_buf(view.win, terminals[next_target].buf)
    elseif win_valid(view and view.win) then
        -- Last member gone: keep the workspace record, close the view.
        pcall(vim.api.nvim_win_close, view.win, false)
        view.win = nil
    end
    refresh_bars()
end

function M.kill_all_workspaces()
    for id in pairs(vim.tbl_extend("force", {}, terminals)) do
        M.kill_term(id)
    end
    for name in pairs(ws_views) do
        hide_ws_float(name)
    end
    local n = W.kill_all()
    vim.notify(
        (n == 0 and "No terminal processes to kill" or (n .. " workspace terminal(s) killed")),
        vim.log.levels.INFO
    )
    refresh_bars()
end

--- Kill every terminal belonging to a workspace. Returns process count.
function M.kill_workspace_terminals(name)
    local n = 0
    for id in pairs(vim.tbl_extend("force", {}, terminals)) do
        if terminals[id].ws == name then
            M.kill_term(id)
            n = n + 1
        end
    end
    hide_ws_float(name)
    return n
end

--- Open a terminal in a workspace (registry-level, no view side effects).
--- @return { id, name, created } or nil
function M.open_in_workspace(ws_name, cmd, opts)
    opts = opts or {}
    W.ensure(ws_name)
    cmd = cmd or vim.o.shell
    local key = W._safe_window_name(opts.key or cmd)

    if not opts.once then
        for _, term in pairs(terminals) do
            if term.ws == ws_name and term.key == key then
                if ws_views[ws_name] then
                    ws_views[ws_name].active_id = term.id
                end
                return { id = term.id, name = term.key, created = false }
            end
        end
    else
        local existing = {}
        for _, term in pairs(terminals) do
            if term.ws == ws_name then
                existing[term.key] = true
            end
        end
        local base = key
        local i = 1
        while existing[key] do
            i = i + 1
            key = base .. "-" .. i
        end
    end

    local term = M.create_term(cmd, {
        key = key,
        ws = ws_name,
        cwd = opts.cwd,
        position = opts.position,
        title = opts.title,
        recipe = opts.recipe,
    })
    if ws_views[ws_name] then
        ws_views[ws_name].active_id = term.id
    end
    return { id = term.id, name = term.key, created = true }
end

-- ----------------------------------------------------------------------------
-- Linking commands
-- ----------------------------------------------------------------------------
function M.link_workspace()
    W.pick_workspace(function(name)
        local dir = W.link(name, vim.fn.getcwd())
        vim.notify("Workspace '" .. name .. "' linked to " .. dir, vim.log.levels.INFO)
    end)
end

function M.unlink_workspace()
    W.pick_workspace(function(name)
        if W.unlink(name) then
            vim.notify("Workspace '" .. name .. "' unlinked", vim.log.levels.INFO)
        end
    end)
end

function M.open_linked_workspace()
    local name = W.open_linked()
    if not name then
        vim.notify("No workspace linked to " .. vim.fn.getcwd(), vim.log.levels.INFO)
    end
    return name
end

-- ----------------------------------------------------------------------------
-- TUI registry
-- ----------------------------------------------------------------------------
local tui_registry = {}

function M.register_tui(name, cmd, position, opts)
    table.insert(tui_registry, {
        name = name,
        cmd = cmd,
        position = position,
        opts = opts or {},
    })
end

function M.show_tui_registry()
    local entries = {}
    for _, e in ipairs(tui_registry) do
        local last = W.get_tui_cmd(e.name)
        entries[#entries + 1] = {
            name = e.name,
            cmd = last or e.cmd,
            is_last = last ~= nil,
            position = e.position,
            opts = e.opts,
        }
    end

    W.portrait_picker("TUI Commands", entries, function(entry)
        return {
            value = entry,
            display = string.format("%-20s → %s%s", entry.name, entry.cmd, entry.is_last and "  (last)" or ""),
            ordinal = entry.name .. " " .. entry.cmd,
        }
    end, function(sel)
        W.set_tui_cmd(sel.name, sel.cmd)
        M.toggle(sel.cmd, { position = sel.position, title = sel.name })
    end)
end

-- ----------------------------------------------------------------------------
-- Persistence (auto-session hooks + exit)
-- ----------------------------------------------------------------------------
--- Snapshot a terminal buffer's scrollback to disk (plain text, capped).
local function snapshot_term(term)
    if not buf_valid(term.buf) or vim.bo[term.buf].buftype ~= "terminal" then
        return
    end
    local tick = vim.api.nvim_buf_get_changedtick(term.buf)
    if term._history_tick == tick then
        return
    end
    local count = vim.api.nvim_buf_line_count(term.buf)
    if count == 0 then
        return
    end
    -- Read only the tail we persist, never the whole 100k-line scrollback.
    local first = math.max(0, count - config.history_lines)
    local lines = vim.api.nvim_buf_get_lines(term.buf, first, count, false)
    local text = table.concat(lines, "\n")
    if text == "" then
        return
    end
    -- Cheap dirty check: unchanged scrollback must not rewrite files every tick.
    local digest = vim.fn.sha256(text)
    if term._history_digest == digest then
        return
    end
    term._history_digest = digest
    term._history_tick = tick

    local path = W.history_path(term.cwd, term.key)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then
        return
    end
    f:write(text)
    f:close()
    os.rename(tmp, path)
end

--- Capture the foreground command of a shell instance into its recipe.
local function update_recipe(term)
    if is_shell_cmd(term.cmd) then
        local fg = foreground_cmd(term)
        if fg then
            term.recipe = fg
        else
            term.recipe = term.cmd
        end
    else
        term.recipe = term.cmd
    end
end

function M.save_session()
    for _, term in pairs(terminals) do
        update_recipe(term)
        snapshot_term(term)
        W.upsert_terminal({
            key = term.key,
            cmd = term.cmd,
            recipe = term.recipe,
            cwd = term.cwd,
            ws = term.ws,
            position = term.opts.position,
            title = term.opts.title,
            is_open = term.open,
        })
    end
    if last_active_id and terminals[last_active_id] then
        W.set_last_active_terminal(terminals[last_active_id].key)
    end
    W.save()
end

--- Rebuild the registry from the journal. Nothing is spawned eagerly except
--- the last-active terminal (the float the operator expects to see back);
--- every other recipe spawns on demand.
function M.restore_session()
    local cwd = vim.fn.fnamemodify(vim.fn.getcwd(), ":p"):gsub("/+$", "")
    local home = vim.fn.fnamemodify("~", ":p"):gsub("/+$", "")
    -- Never resurrect home/root as a project (auto-session suppresses them too).
    if cwd == home or cwd == "/" then
        return
    end
    if M._restored_cwd == cwd then
        return
    end

    -- Claim the project BEFORE asking whether state exists: the journal is
    -- project-scoped, not cwd-scoped.
    W.set_project(cwd)
    if not W.has_journal() then
        return
    end
    M._restored_cwd = cwd

    local seen = {}
    for _, t in pairs(terminals) do
        seen[t.key] = true
    end

    local entries = W.journal_terminals()
    local restored = {}
    for _, rec in ipairs(entries) do
        if rec.key and rec.key ~= "" and not seen[rec.key] then
            local term = M.create_term(rec.cmd, {
                key = rec.key,
                recipe = rec.recipe,
                cwd = rec.cwd,
                position = rec.position,
                title = rec.title,
                ws = rec.ws,
            })
            -- A shell that had a TUI in the foreground re-launches that TUI
            -- (then returns to a shell when it exits).
            if is_shell_cmd(term.cmd) and rec.recipe and not is_shell_cmd(rec.recipe) then
                term.pending_recipe = rec.recipe
            end
            seen[rec.key] = true
            table.insert(restored, term)
        end
    end

    -- EAGER restore: every recorded instance becomes a real running terminal
    -- immediately (hidden). Lazy "ghosts" made a restored session look like
    -- only half of it came back, and cycling had to spawn mid-navigation.
    for _, term in ipairs(restored) do
        if not is_alive(term) then
            spawn(term)
        end
    end

    -- Show exactly one: the last-active, else the first recorded open one,
    -- else the first restored.
    local open_key = W.last_active_terminal()
    local open_term = open_key and get_term_by_key(open_key) or nil
    local open_id = open_term and open_term.id or nil
    if not open_id then
        for _, rec in ipairs(entries) do
            local t = get_term_by_key(rec.key)
            if t and (rec.is_open or (rec.key == open_key)) then
                open_id = t.id
                break
            end
        end
    end
    if not open_id and restored[1] then
        open_id = restored[1].id
    end

    -- Restore everything, but DO NOT auto-open a float. Opening one at
    -- startup made the first C-t hide it (read as "C-t does not pull it
    -- up"). C-t now always summons the last-active restored instance.
    if open_id then
        last_active_id = open_id
    end
end

--- Close views without touching processes (dashboard / session switch).
function M.cleanup(opts)
    opts = opts or {}
    if opts.save then
        M.save_session()
    end

    for _, term in pairs(terminals) do
        hide_term_window(term)
    end
    for name, view in pairs(ws_views) do
        hide_ws_float(name)
        view.active_id = nil
    end

    if opts.delete_buffers then
        for id in pairs(vim.tbl_extend("force", {}, terminals)) do
            M.kill_term(id)
        end
        last_active_id = nil
    end
end

-- ----------------------------------------------------------------------------
-- Setup
-- ----------------------------------------------------------------------------
function M.setup(opts)
    config = vim.tbl_deep_extend("force", config, opts or {})
    W.setup({})
    W.set_project(vim.fn.getcwd())

    local function setup_bar_hl()
        vim.api.nvim_set_hl(0, config.bar_hl, { fg = "#282828", bg = "#83a598", bold = true })
        vim.api.nvim_set_hl(0, "TerminalBarActive", { fg = "#fbf1c7", bg = "#83a598", bold = true })
        vim.api.nvim_set_hl(0, "TerminalBarInactive", { fg = "#3c3836", bg = "#83a598" })
    end
    setup_bar_hl()
    vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("TerminalBarHighlight", { clear = true }),
        callback = setup_bar_hl,
        desc = "Re-apply terminal bar highlight on colorscheme change",
    })

    _G.Poptui = M.toggle_popup

    M.register_tui("Terminal", vim.o.shell)
    M.register_tui("Lazygit", "lazygit")
    M.register_tui("Glow", "glow")
    M.register_tui("Noter", "noter")
    M.register_tui("Aart", "aart")
    M.register_tui("Lazydocker", "lazydocker")
    M.register_tui("Docker Logs", "docker compose logs -f")
    M.register_tui("Btop", "btop", nil, { use_theme = false })
    M.register_tui("File Manager", "yazi")
    M.register_tui("Make Run", "make run")
    M.register_tui("Make Clean", "make clean")
    M.register_tui("Qwen Full", "qwen -a -y")

    local group = vim.api.nvim_create_augroup("TerminalManager", { clear = true })

    -- Recipes are persisted on exit; processes die with the editor (native
    -- terminal buffers cannot outlive their owning process, by design).
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
            M.save_session()
        end,
        desc = "Persist terminal recipes on exit",
    })

    -- Reboot/crash durability: a hard shutdown never runs VimLeavePre, so
    -- journal + scrollback + foreground command are snapshotted periodically.
    if persist_timer then
        persist_timer:stop()
        persist_timer:close()
    end
    persist_timer = (vim.uv or vim.loop).new_timer()
    persist_timer:start(
        config.persist_ms,
        config.persist_ms,
        vim.schedule_wrap(function()
            if next(terminals) ~= nil then
                M.save_session()
            end
        end)
    )

    vim.api.nvim_create_user_command("TerminalDebug", function()
        local out = {
            "cwd=" .. vim.fn.getcwd(),
            "project=" .. W.project(),
            "restored_cwd=" .. tostring(M._restored_cwd),
            "persist_timer=" .. tostring(persist_timer ~= nil),
        }
        for _, t in ipairs(M.list_terminals()) do
            local term = terminals[t.id]
            out[#out + 1] = string.format(
                "%s id=%d gen=%s alive=%s dead=%s open=%s pid=%s exit=%s cmd=%s recipe=%s ws=%s",
                t.key,
                t.id,
                tostring(term and term.gen),
                tostring(t.alive),
                tostring(term and term.dead),
                tostring(t.open),
                tostring(term and term.pid),
                tostring(term and term.last_exit),
                tostring(term and term.cmd),
                tostring(term and term.recipe),
                tostring(term and term.ws)
            )
        end
        local path = "/tmp/nvim-term-debug.txt"
        vim.fn.writefile(out, path)
        print("terminal state -> " .. path)
    end, { desc = "Dump terminal registry state for debugging" })

    -- Restore the last-active instance once the session has settled.
    vim.api.nvim_create_autocmd("VimEnter", {
        group = group,
        callback = function()
            -- auto-session may still be restoring the project cwd; give its
            -- post_restore hook the first shot, then act if it did not.
            vim.defer_fn(function()
                M.restore_session()
            end, 400)
        end,
        desc = "Restore terminal registry after session load",
    })
end

-- ----------------------------------------------------------------------------
-- Keymaps
-- ----------------------------------------------------------------------------
vim.keymap.set("n", "<C-t>", M.toggle_last_active, { desc = "Terminal: Toggle last-active" })
vim.keymap.set("n", "<C-j>", M.cycle_next, { desc = "Terminal: Next" })
vim.keymap.set("n", "<C-k>", M.cycle_prev, { desc = "Terminal: Prev" })
vim.keymap.set("n", "<C-n>", function()
    M.new_term(vim.o.shell, {})
end, { desc = "Terminal: New instance" })
vim.keymap.set("n", "<C-d>", M.kill_current, { desc = "Terminal: Kill current" })
vim.keymap.set("n", "<leader>tz", M.open_primary, { desc = "Open primary terminal" })
vim.keymap.set("n", "<leader>tn", function()
    M.new_term(vim.o.shell, {})
end, { desc = "New terminal instance" })
vim.keymap.set("n", "<leader>ts", M.switch_terminal, { desc = "Switch Terminal" })
vim.keymap.set("n", "<leader>tt", M.show_tui_registry, { desc = "TUI Registry" })
vim.keymap.set("n", "<leader>tw", M.switch_workspace, { desc = "Workspaces: Switch" })
vim.keymap.set("n", "<leader>tN", M.new_workspace, { desc = "Workspaces: New" })
vim.keymap.set("n", "<leader>tK", M.kill_workspace, { desc = "Workspaces: Kill" })
vim.keymap.set("n", "<leader>tW", function()
    M.new_ws_window(nil, vim.o.shell)
end, { desc = "Workspaces: New terminal (shell)" })
vim.keymap.set("n", "<leader>tC", M.new_ws_window_prompt, { desc = "Workspaces: New terminal (command)" })
vim.keymap.set("n", "<leader>tL", M.link_workspace, { desc = "Workspaces: Link to project cwd" })
vim.keymap.set("n", "<leader>tU", M.unlink_workspace, { desc = "Workspaces: Unlink" })
vim.keymap.set("n", "<leader>tO", M.open_linked_workspace, { desc = "Workspaces: Open linked" })

-- Singleton TUI keys
vim.keymap.set("n", "<leader>jj", function()
    M.toggle("lazygit")
end, { desc = "Toggle Lazygit" })
vim.keymap.set("n", "<leader>jd", function()
    M.toggle("lazydocker")
end, { desc = "Toggle Lazydocker" })
vim.keymap.set("n", "<leader>dl", function()
    M.toggle("docker compose logs -f")
end, { desc = "Docker Compose Logs" })
vim.keymap.set("n", "<leader>jt", function()
    M.toggle("btop", { use_theme = false })
end, { desc = "Toggle Btop" })
vim.keymap.set("n", "<leader>jf", function()
    M.toggle("yazi")
end, { desc = "Toggle File Manager (Yazi)" })
vim.keymap.set("n", "<leader>mg", function()
    M.toggle("glow")
end, { desc = "Make: Glow" })
vim.keymap.set("n", "<leader>mr", function()
    M.toggle("make run")
end, { desc = "Make: Run" })
vim.keymap.set("n", "<leader>mc", function()
    M.toggle("make clean")
end, { desc = "Make: Clean" })

return M
