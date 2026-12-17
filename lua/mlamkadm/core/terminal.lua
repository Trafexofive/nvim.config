-- /lua/mlamkadm/core/terminal.lua
-- Terminal Management System -- termd-owned PTYs behind native floats.
--
-- Contract:
--   * termd (mlamkadm.core.termd) owns every process and its raw ANSI
--     scrollback. Each float is a Neovim terminal buffer running
--     'termd attach <session>' as a raw relay client.
--   * Hiding the float, or quitting Neovim, only detaches the client:
--     the process keeps running in the daemon (same PID) and reattach
--     replays the raw colored scrollback.
--   * Because the buffer is a genuine terminal buffer, normal mode
--     behaves like any other buffer: hjkl / w / b / gg / G / page scroll,
--     visual mode + yank + search all work. Terminal-mode input is one
--     <C-Esc> away; ONLY <C-t> and <C-Esc> are bound in terminal mode.
--   * Singleton by key: one lazygit instance per project, forever.
--   * <C-t> strict toggle of the LAST-ACTIVE terminal (never cycles);
--     <C-j>/<C-k> cycle (normal mode); <C-d> kills current then pulls up
--     the next live one; <C-n>/<leader>tn spawn a NEW instance.
--   * Workspaces are named GROUPS of instances. The group float displays
--     the active member; its winbar dots + <C-j>/<C-k> cycle members.
--   * Persistence: the UI registry (key/cmd/cwd/ws/session) is journaled
--     per project. termd separately persists cwd/command/foreground
--     command per session, so after a machine reboot 'termd restore'
--     recreates sessions and re-runs the captured foreground TUI.
--     Process memory itself cannot survive a reboot (same limit as
--     tmux/zellij); editor restarts preserve the real process.
--
local W = require("mlamkadm.core.workspace")
local D = require("mlamkadm.core.termd")

local M = {}

-- ----------------------------------------------------------------------------
-- Configuration
-- ----------------------------------------------------------------------------
local config = {
    -- No border: the popup is a clean rectangle with a winbar (top status bar)
    -- instead of a titled outline. Values below are defaults; persisted
    -- operator settings (core.settings, :Settings TUI) override them.
    style = "floating", -- floating | fullscreen | bottom | right | left
    border = "none",
    width = 0.9,
    height = 0.85,
    position = "center", -- floating only
    title = "Terminal",
    bar_hl = "TerminalBar",
    close_key = "<C-t>",
    winblend = 0,
    zindex = 50,
    scrollback = 100000,
    shell = "/bin/zsh",
    restore = true,
}

do
    local ok, S = pcall(require, "mlamkadm.core.settings")
    if ok and S.terminal_config then
        config = vim.tbl_deep_extend("force", config, S.terminal_config())
    end
end

-- ----------------------------------------------------------------------------
-- State
-- ----------------------------------------------------------------------------
-- Terminal registry:
--   { id, key, cmd, recipe, cwd, ws, buf, win, pid, opts, open, dead, killing }
local terminals = {}
local next_id = 1
local last_active_id = nil
local bar_timer = nil
local ensure_restored
local live_cache = {}
local live_fetching = false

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

--- Is an attach client currently bound to a valid terminal buffer?
local function is_attached(term)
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

--- A terminal is live when its termd session is alive; the buffer is only a
--- client and may be detached/reattached without the process dying.
local function is_alive(term)
    if not term then
        return false
    end
    if term.session_alive == false then
        return false
    end
    return term.session_alive == true or is_attached(term)
end

-- Project scoping: the registry is global across projects, but keys
-- ("primary", "shell-1") collide between them. Navigation/lookup must
-- only see the current project's terms; other projects' terms stay
-- alive in the daemon, hidden, untouched.
local function norm_cwd(p)
    if p == nil or p == "" then
        return nil
    end
    return vim.fn.fnamemodify(p, ":p"):gsub("/+$", "")
end

local function in_current_project(term)
    local p = norm_cwd(term.cwd)
    if p == nil then
        return true
    end
    local ok, proj = pcall(function()
        return norm_cwd(W.project())
    end)
    if not ok or proj == nil then
        return true
    end
    return p == proj
end

local function get_term_by_key(key)
    for _, term in pairs(terminals) do
        if term.key == key and in_current_project(term) then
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
        if n and in_current_project(t) then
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
        if t.key and t.key:match("^shell%-(%d+)$") and in_current_project(t) and (not best or t.id > best.id) then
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
        local in_scope = in_current_project(term)
        if scope == "global" then
            in_scope = in_scope and term.ws == nil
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
        local in_scope = in_current_project(term)
        if scope == "global" then
            in_scope = in_scope and term.ws == nil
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
local function trunc_disp(str, width)
    if vim.fn.strdisplaywidth(str) <= width then
        return str
    end
    local out, w = "", 0
    for ch in str:gmatch(".") do
        local cw = vim.fn.strdisplaywidth(ch)
        if w + cw > width - 1 then
            break
        end
        out = out .. ch
        w = w + cw
    end
    return out .. "…"
end

--- Short human label for a command line (daemon fg capture is
--- shell-quoted: 'btop', './cortex-mk3' '--name' 'x' ...). Shows the
--- program basename plus the first positional arg, truncated.
local function short_program(cmdline)
    if not cmdline or cmdline == "" then
        return ""
    end
    local toks = {}
    for tok in cmdline:gmatch("[^%s]+") do
        tok = tok:gsub("^'", ""):gsub("'$", ""):gsub('^"', ""):gsub('"$', "")
        if tok ~= "" then
            table.insert(toks, tok)
        end
    end
    if #toks == 0 then
        return ""
    end
    local prog = toks[1]:match("([^/]+)$") or toks[1]
    local parts = { prog }
    for i = 2, math.min(3, #toks) do
        if toks[i]:sub(1, 1) == "-" then
            break
        end
        table.insert(parts, toks[i])
    end
    return trunc_disp(table.concat(parts, " "), 36)
end

--- What is running in this terminal right now: the daemon-captured
--- foreground program when there is one, else the shell / command.
local function running_label(term)
    if term.session then
        local live = live_cache[term.session]
        if live and live.fg and live.fg ~= "" then
            return short_program(live.fg)
        end
        if live and not live.alive then
            return "exited"
        end
    end
    if is_shell_cmd(term.cmd) then
        return term.cmd:match("([^/]+)$") or "shell"
    end
    return short_program(term.cmd)
end

-- Git branch per cwd, refreshed async by the poller (never fork in render).
local function cwd_label(term)
    local cwd = term.cwd or vim.fn.getcwd()
    local name = vim.fn.fnamemodify(cwd, ":t")
    return name == "" and cwd or name
end

local branch_cache = {} -- cwd -> { text, at }
local function branch_label(term)
    local cwd = term.cwd or vim.fn.getcwd()
    local hit = branch_cache[cwd]
    return hit and hit.text or ""
end

local function render_bar(term, active_id)
    local ids = {}
    for id, t in pairs(terminals) do
        if (term.ws and t.ws == term.ws) or (not term.ws and not t.ws and in_current_project(t)) then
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

    -- Right segment: key · running · cwd · branch · workspace · size.
    local shown = active_id and terminals[active_id] or term
    local right = ""
    if shown and shown.key then
        local parts = { shown.key, running_label(shown), cwd_label(shown) }
        local br = branch_label(shown)
        if br ~= "" then
            table.insert(parts, br)
        end
        if shown.ws and shown.ws ~= "" then
            table.insert(parts, shown.ws)
        end
        local live = shown.session and live_cache[shown.session]
        if live and live.size and live.size ~= "" then
            table.insert(parts, (live.size:gsub("x", "×")))
        end
        right = table.concat(parts, " · ")
        local winw = vim.o.columns
        if shown.win and vim.api.nvim_win_is_valid(shown.win) then
            winw = vim.api.nvim_win_get_width(shown.win)
        end
        local dots_w = 2 + #ids * 2
        right = trunc_disp(right, math.max(12, winw - dots_w - 6))
    end

    -- Bar background only behind the node/tab cluster (left); the
    -- fill and the right-hand info stay on the plain float bg.
    local left = string.format("%%#%s#  %s  %%*%%#NormalFloat#", config.bar_hl, bar)
    if right ~= "" then
        return left .. "%= %#TerminalBarInfo# " .. right .. " %*"
    end
    return left .. " %*"
end

local function refresh_bars_inner()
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

--- Fetch daemon liveness/foreground info async, then repaint bars.
local function fetch_live(cb)
    if live_fetching then
        if cb then
            cb()
        end
        return
    end
    live_fetching = true
    D.live_sessions_async(function(map)
        live_fetching = false
        live_cache = map or {}
        -- Refresh git branches for visible terminals' cwds (15s TTL).
        local now = vim.uv.now()
        local seen_cwd = {}
        local function consider(cwd)
            if not cwd or seen_cwd[cwd] then
                return
            end
            seen_cwd[cwd] = true
            local hit = branch_cache[cwd]
            if hit and now - hit.at < 15000 then
                return
            end
            branch_cache[cwd] = { text = hit and hit.text or "", at = now }
            pcall(vim.system, { "git", "-C", cwd, "rev-parse", "--abbrev-ref", "HEAD" }, { text = true }, function(res)
                local txt = ""
                if res and res.code == 0 and res.stdout then
                    txt = vim.trim(res.stdout)
                    if txt == "HEAD" then
                        txt = ""
                    end
                end
                vim.schedule(function()
                    branch_cache[cwd] = { text = txt, at = vim.uv.now() }
                    refresh_bars_inner()
                end)
            end)
        end
        for _, t in pairs(terminals) do
            if win_valid(t.win) then
                consider(t.cwd)
            end
        end
        for _, view in pairs(ws_views) do
            if win_valid(view.win) and view.active_id and terminals[view.active_id] then
                consider(terminals[view.active_id].cwd)
            end
        end
        if cb then
            cb()
        end
    end)
end

local refresh_bars
refresh_bars = function()
    refresh_bars_inner()
    fetch_live(function()
        refresh_bars_inner()
    end)
end

-- ----------------------------------------------------------------------------
-- Spawn / teardown
-- ----------------------------------------------------------------------------
local on_term_exit
local hide_term_window
local show_term_float

--- Stable termd session name for this instance.
local function session_name(term)
    local cwd = term.cwd or vim.fn.getcwd()
    local hash = vim.fn.sha256(cwd):sub(1, 8)
    local ws = term.ws
    if ws == nil or ws == vim.NIL or ws == "" then
        ws = "g"
    end
    local raw = string.format("nvim-%s-%s-%s", hash, ws, term.key)
    return (raw:gsub("[^%w%-_%.]", "_"))
end

--- Initial PTY size for a new daemon session, following the popup style.
local function effective_dims(term)
    local wr = term.opts.width or config.width
    local hr = term.opts.height or config.height
    local style = config.style or "floating"
    if style == "fullscreen" then
        return vim.o.lines, vim.o.columns
    elseif style == "bottom" then
        return math.max(10, math.floor(vim.o.lines * hr)), vim.o.columns
    elseif style == "right" or style == "left" then
        return vim.o.lines, math.max(20, math.floor(vim.o.columns * wr))
    end
    return math.max(10, math.floor(vim.o.lines * hr)), math.max(20, math.floor(vim.o.columns * wr))
end

--- Ensure termd owns a live session for this instance. The daemon owns the
--- process; this buffer is only a raw relay client. live_map (optional) is
--- a D.live_sessions() snapshot shared by the caller (restore passes one
--- map for all terms instead of forking 'termd list' per terminal).
local function ensure_daemon_session(term, live_map)
    if term._ensuring then
        return term.session_alive == true
    end
    term._ensuring = true
    local ok, result = pcall(function()
        local name = term.session or session_name(term)
        term.session = name
        local map = live_map or D.live_sessions()
        if map == nil then
            vim.wait(300)
            map = D.live_sessions()
        end
        if map == nil then
            -- Daemon unreachable: NEVER create blind. CREATE replaces the
            -- session in the daemon and kills its process group — that is
            -- how a live pi session got destroyed on a slow LIST reply.
            term.session_alive = false
            return false
        end
        local live = map[name]
        if live and live.alive then
            term.session_alive = true
            return true
        end
        -- First migration from the old native journal: a shell that had a TUI in
        -- the foreground restores that TUI instead of a bare shell.
        local cmd = term.restore_cmd or (is_shell_cmd(term.cmd) and "" or term.cmd)
        term.restore_cmd = nil
        -- Size the PTY like the float it will be shown in (the attach client
        -- re-sizes on attach, but a TUI started at lines-4 misrenders first).
        local rows, cols = effective_dims(term)
        local out = D.create(name, term.cwd or vim.fn.getcwd(), cmd, rows, cols)
        if out and out:find("OK", 1, true) then
            term.session_alive = true
            if live_map then
                live_map[name] = { alive = true }
            end
            return true
        end
        local map2 = D.live_sessions()
        live = map2 and map2[name]
        term.session_alive = live ~= nil and live.alive or false
        return term.session_alive
    end)
    term._ensuring = false
    if not ok then
        term.session_alive = false
        return false
    end
    return result
end

local function spawn(term)
    if win_valid(term.win) then
        hide_term_window(term)
    end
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
    term.cwd = cwd

    if not ensure_daemon_session(term) then
        vim.notify("termd: cannot start session '" .. tostring(term.session) .. "'", vim.log.levels.ERROR)
        term.dead = true
        return false
    end

    term.dead = false
    term.gen = (term.gen or 0) + 1
    local gen = term.gen
    local ok, job = pcall(vim.api.nvim_buf_call, term.buf, function()
        return vim.fn.termopen(D.attach_cmd(term.session), {
            on_exit = function(_, code)
                vim.schedule(function()
                    on_term_exit(term.id, gen, code)
                end)
            end,
        })
    end)
    if not ok or not job or job <= 0 then
        vim.notify("termd: attach failed for '" .. tostring(term.session) .. "'", vim.log.levels.ERROR)
        term.dead = true
        return false
    end
    term.job = job
    term.attached = true
    term.open = false
    vim.b[term.buf].mlamkadm_term_key = term.key
    vim.b[term.buf].mlamkadm_term_ws = term.ws

    -- Terminal-mode specials: close key, C-Esc (leave terminal mode), C-d
    -- (kill this terminal node), and C-S-j/C-S-k (cycle from terminal mode).
    -- Plain C-j/C-k/C-n stay with the shell in terminal mode; normal mode
    -- gets C-j/C-k cycling below.
    local km = { noremap = true, silent = true, buffer = term.buf }
    vim.keymap.set("t", config.close_key, function()
        M.toggle(term.id)
    end, km)
    vim.keymap.set("t", "<C-Esc>", function()
        vim.api.nvim_feedkeys(string.char(28) .. string.char(14), "n", false)
    end, km)
    -- C-d kills the current terminal node in terminal mode too.
    vim.keymap.set("t", "<C-d>", function()
        M.kill_current()
    end, km)
    -- Normal-mode maps live on the buffer as well so cycling/kill works in
    -- terminal-normal regardless of global map ordering or terminal protocol.
    vim.keymap.set("n", "<C-j>", function()
        M.cycle_prev()
    end, km)
    vim.keymap.set("n", "<C-k>", function()
        M.cycle_next()
    end, km)
    vim.keymap.set("n", "<C-d>", function()
        M.kill_current()
    end, km)
    local function cycle_from_term(dir)
        if dir == "prev" then
            M.cycle_prev()
        else
            M.cycle_next()
        end
        if vim.api.nvim_get_mode().mode ~= "t" then
            vim.cmd("startinsert")
        end
    end
    vim.keymap.set({ "t", "i" }, "<C-S-j>", function()
        cycle_from_term("prev")
    end, km)
    vim.keymap.set({ "t", "i" }, "<C-S-k>", function()
        cycle_from_term("next")
    end, km)
    return true
end

--- Kill the daemon session and the local relay.
local function kill_process(term)
    if term.session then
        D.kill(term.session)
    end
    term.session_alive = false
    if term.buf and buf_valid(term.buf) then
        local chan = vim.b[term.buf].terminal_job_id
        if chan and chan > 0 then
            pcall(vim.fn.jobstop, chan)
        end
    end
    term.job = nil
    term.attached = false
    term.dead = true
end

--- The attach CLIENT exited. The daemon session may still be alive.
on_term_exit = function(id, gen, code)
    local term = terminals[id]
    if not term or term.killing then
        return
    end
    if gen and term.gen ~= gen then
        return
    end
    if vim.v.exiting ~= 0 then
        term.attached = false
        return
    end
    term.last_exit = code
    term.attached = false
    local live_map = D.live_sessions()
    if live_map == nil then
        term._exit_retry = (term._exit_retry or 0) + 1
        if term._exit_retry <= 2 then
            local rid = id
            local rgen = gen
            vim.defer_fn(function()
                local t2 = terminals[rid]
                if t2 and t2.gen == rgen and not t2.killing then
                    on_term_exit(rid, rgen, code)
                end
            end, 200)
            return
        end
        term.session_alive = false
    else
        local live = live_map[term.session]
        term.session_alive = live ~= nil and live.alive or false
    end
    term._exit_retry = nil
    -- Relay died but the daemon session lives (server dropped the client
    -- on queue overflow / attach-replace): reattach instead of vanishing.
    if term.session_alive and not term.killing and win_valid(term.win) then
        local now = vim.uv.now()
        if not term._reattach_at or now - term._reattach_at > 10000 then
            term._reattach_at = now
            term._reattach_n = 0
        end
        term._reattach_n = (term._reattach_n or 0) + 1
        if term._reattach_n <= 3 then
            local id2 = id
            vim.schedule(function()
                local t2 = terminals[id2]
                if t2 and not t2.killing and t2.session_alive then
                    if spawn(t2) then
                        show_term_float(t2, true)
                    end
                end
            end)
            return
        end
    end
    if not term.session_alive then
        -- Natural exit (shell EOF via C-d, exit command, command finished):
        -- remove the terminal node outright -- close float, drop buffer,
        -- delete registry/journal node so its winbar dot disappears.
        term.dead = true
        term.killing = true
        term.gen = (term.gen or 0) + 1
        if win_valid(term.win) then
            pcall(vim.api.nvim_win_close, term.win, false)
        end
        term.win = nil
        term.open = false
        if buf_valid(term.buf) then
            pcall(vim.api.nvim_buf_delete, term.buf, { force = true })
        end
        term.buf = nil
        terminals[id] = nil
        pcall(W.remove_terminal, term.key)
        pcall(M.save_session)
        if last_active_id == id then
            last_active_id = nil
        end
        for name, view in pairs(ws_views) do
            if view.active_id == id then
                local next_id = nil
                for other_id, other in pairs(terminals) do
                    if other.ws == name and other_id ~= id and is_attached(other) then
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
        return
    end
    if win_valid(term.win) then
        pcall(vim.api.nvim_win_close, term.win, false)
        term.win = nil
    end
    term.open = false
    refresh_bars()
end

-- ----------------------------------------------------------------------------
-- Float machinery
-- ----------------------------------------------------------------------------
local function create_geometry(width_ratio, height_ratio, position)
    local screen_width = vim.o.columns
    local screen_height = vim.o.lines
    local style = config.style or "floating"
    local has_border = config.border and config.border ~= "none"
    local b = has_border and 2 or 0

    if style == "fullscreen" then
        return {
            relative = "editor",
            width = screen_width,
            height = screen_height,
            row = 0,
            col = 0,
            border = "none",
            style = "minimal",
            zindex = config.zindex,
        }
    end

    if style == "bottom" then
        local outer_h = math.max(1, math.floor(screen_height * (height_ratio or config.height)))
        return {
            relative = "editor",
            width = screen_width - b,
            height = outer_h - b,
            row = screen_height - outer_h + (b / 2),
            col = b / 2,
            border = config.border,
            style = "minimal",
            zindex = config.zindex,
        }
    end

    if style == "right" or style == "left" then
        local outer_w = math.max(1, math.floor(screen_width * (width_ratio or config.width)))
        return {
            relative = "editor",
            width = outer_w - b,
            height = screen_height - b,
            row = b / 2,
            col = style == "right" and (screen_width - outer_w + b / 2) or (b / 2),
            border = config.border,
            style = "minimal",
            zindex = config.zindex,
        }
    end

    -- floating (default)
    local width = math.floor(screen_width * (width_ratio or config.width))
    local height = math.floor(screen_height * (height_ratio or config.height))
    local row = math.floor((screen_height - height) / 2)
    local col = math.floor((screen_width - width) / 2)

    local pos = position or config.position or "center"
    if pos == "right" then
        col = screen_width - width - 2
    elseif pos == "left" then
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

hide_term_window = function(term)
    if win_valid(term.win) then
        pcall(vim.api.nvim_win_close, term.win, false)
    end
    term.win = nil
    term.open = false
end

show_term_float = function(term, stay_normal)
    -- Session liveness is not enough: the buffer is an attach client. If it
    -- is not attached, (re)attach (which replays the daemon's colored ring).
    if not is_attached(term) then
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

    local ws = opts.ws
    if ws == vim.NIL or ws == "" then
        ws = nil
    end
    local term = {
        id = id,
        key = key,
        cmd = cmd or vim.o.shell,
        recipe = opts.recipe or cmd or vim.o.shell,
        cwd = opts.cwd or vim.fn.getcwd(),
        ws = ws,
        opts = opts,
        buf = nil,
        win = nil,
        open = false,
        dead = true,
        session_alive = false,
    }
    terminals[id] = term
    -- Journal immediately: the registry must survive SIGKILL/reboot,
    -- not just clean exits (VimLeavePre never runs on power loss).
    pcall(M.save_session)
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

--- Apply persisted settings live: update popup config and re-geometry
--- every currently visible float (terminal floats + workspace views).
function M.apply_settings(new_cfg)
    if not new_cfg then
        return
    end
    local old_close = config.close_key
    for k, v in pairs(new_cfg) do
        config[k] = v
    end
    if config.shell then
        vim.o.shell = config.shell
    end
    if old_close ~= config.close_key then
        pcall(vim.api.nvim_del_keymap, "n", old_close)
        vim.keymap.set("n", config.close_key, M.toggle_last_active, { desc = "Terminal: Toggle last-active" })
        for _, term in pairs(terminals) do
            if buf_valid(term.buf) then
                pcall(vim.api.nvim_buf_del_keymap, term.buf, "t", old_close)
                vim.keymap.set("t", config.close_key, function()
                    M.toggle(term.id)
                end, { noremap = true, silent = true, buffer = term.buf, desc = "Hide terminal" })
            end
        end
    end
    for _, term in pairs(terminals) do
        if win_valid(term.win) then
            pcall(
                vim.api.nvim_win_set_config,
                term.win,
                create_geometry(term.opts.width, term.opts.height, term.opts.position)
            )
            pcall(vim.api.nvim_win_set_option, term.win, "winblend", config.winblend)
        end
    end
    for name, view in pairs(ws_views) do
        if win_valid(view.win) then
            local active = view.active_id and terminals[view.active_id]
            local geo = create_geometry(
                active and active.opts.width,
                active and active.opts.height,
                active and active.opts.position
            )
            pcall(vim.api.nvim_win_set_config, view.win, geo)
        end
    end
    refresh_bars()
end

--- Strip ANSI/control sequences for the plain-text history view.
local function strip_ansi(text)
    text = text:gsub("\27%][^\7]*\7", "") -- OSC ... BEL
    text = text:gsub("\27%][^\27]*\27\\", "") -- OSC ... ST
    text = text:gsub("\27%[[0-9;?]*[A-Za-z@-~]", "") -- CSI
    text = text:gsub("\27[@-Z\\-_]", "") -- Fe escapes / intermediates
    text = text:gsub("[%z\1-\8\11-\31\127]", "")
    return text
end

--- Open the full recorded output of a terminal as a searchable,
--- yankable text buffer. Neovim terminal buffers are bounded by what
--- the vterm retained (alt-screen TUIs replace scrollback entirely);
--- the daemon keeps the raw log, so this is the copy-mode equivalent:
--- search (/), visual-select and yank across the whole session.
--- @param id_or_nil terminal id (default: visible or last-active)
function M.open_history(id_or_nil)
    local term = nil
    if id_or_nil and terminals[id_or_nil] then
        term = terminals[id_or_nil]
    else
        local vis = visible_id()
        term = (vis and terminals[vis]) or (last_active_id and terminals[last_active_id]) or nil
    end
    if not term then
        local ids = registered_ids(nil)
        term = ids[1] and terminals[ids[1]] or nil
    end
    if not term or not term.session then
        vim.notify("No terminal session to show history for", vim.log.levels.WARN)
        return
    end
    local raw = D.history(term.session)
    if not raw or raw == "" then
        vim.notify("No recorded history for session " .. tostring(term.session), vim.log.levels.WARN)
        return
    end
    local text = strip_ansi(raw)
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        table.insert(lines, line)
    end
    while #lines > 0 and lines[#lines] == "" do
        table.remove(lines)
    end
    if #lines == 0 then
        lines = { "(history is empty after stripping terminal escapes)" }
    end

    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "log"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    local geo = create_geometry(term.opts.width, term.opts.height, term.opts.position)
    geo.title = " History: " .. term.key .. " "
    geo.title_pos = "center"
    local win = vim.api.nvim_open_win(buf, true, geo)
    vim.api.nvim_win_set_option(win, "winblend", config.winblend)
    vim.wo[win].wrap = false
    vim.api.nvim_win_set_cursor(win, { #lines, 0 })

    local function close()
        if vim.api.nvim_win_is_valid(win) then
            vim.api.nvim_win_close(win, true)
        end
    end
    local map = { buffer = buf, silent = true, nowait = true }
    vim.keymap.set("n", "q", close, map)
    vim.keymap.set("n", "<Esc>", close, map)
    vim.keymap.set("n", "<C-t>", close, map)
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
    ensure_restored()
    if last_active_id and terminals[last_active_id] and not in_current_project(terminals[last_active_id]) then
        last_active_id = nil
    end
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
        if term and in_current_project(term) and win_valid(term.win) then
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
    ensure_restored()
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

--- Pick the id after (dir=next) or before (dir=prev) cur within ids,
--- wrapping. A nil/invalid cur picks the first (next) or last (prev).
local function adjacent_id(ids, cur, dir)
    local n = #ids
    if n == 0 then
        return nil
    end
    local idx = cur and index_of(ids, cur)
    if not idx then
        return dir == "prev" and ids[n] or ids[1]
    end
    if dir == "prev" then
        return ids[((idx - 2) % n) + 1]
    end
    return ids[(idx % n) + 1]
end

--- If the deferred restore has not run for this cwd yet (user pulled a
--- terminal up during the startup window), run it now. Idempotent via
--- the _restored_cwd guard inside restore_session.
ensure_restored = function()
    local cwd = vim.fn.fnamemodify(vim.fn.getcwd(), ":p"):gsub("/+$", "")
    if M._restored_cwd ~= cwd then
        pcall(M.restore_session)
    end
end

local function cycle_registry(dir)
    ensure_restored()
    local cur = visible_id()
    if not cur then
        local ws_name = visible_ws()
        if ws_name then
            return M.cycle_workspace(ws_name, dir)
        end
        -- No popup visible: cycle relative to the last-active instance
        -- (in its own scope) and stay in normal mode. Previously this
        -- ignored dir entirely and just re-toggled last-active.
        local ids = registered_ids(nil)
        if #ids == 0 then
            return
        end
        local last = last_active_id and terminals[last_active_id]
        if last and last.ws then
            ids = {}
            for _, t in ipairs(M.workspace_terms(last.ws)) do
                table.insert(ids, t.id)
            end
        elseif last then
            ids = registered_ids("global")
        end
        local target = adjacent_id(ids, last_active_id, dir)
        if target then
            return M.toggle(target, nil, true)
        end
        return
    end

    local ids = registered_ids("global")
    if #ids < 2 then
        return
    end
    local target = adjacent_id(ids, cur, dir)
    if not target or not terminals[target] then
        return
    end
    -- Cycling never enters terminal mode: the operator presses C-t/i when
    -- they actually want to type.
    hide_term_window(terminals[cur])
    M.toggle(target, nil, true)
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
    pcall(M.save_session)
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
        local ids0 = registered_ids("global")
        target = ids0[1]
    end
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
    -- Same rule as show_term_float: a live daemon session with no attach
    -- client buffer crashes nvim_win_set_buf/open_win on a nil buffer.
    if not is_attached(term) then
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
        if not is_attached(term) then
            spawn(term)
        end
        vim.api.nvim_win_set_buf(view.win, term.buf)
        refresh_bars()
        last_active_id = target
        -- No startinsert: cycling stays in normal mode (see cycle_registry).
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
        local nt = terminals[next_target]
        if not is_attached(nt) then
            spawn(nt)
        end
        if buf_valid(nt.buf) then
            vim.api.nvim_win_set_buf(view.win, nt.buf)
        end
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
-- Persistence (UI journal + termd state)
-- ----------------------------------------------------------------------------
function M.save_session()
    -- Only this project's terminals belong in this project's journal.
    -- Previously every registry entry was upserted, so switching cwd wrote
    -- other projects' terminals (with foreign sessions/cwds) into the
    -- current journal; they showed as extra winbar dots that navigation
    -- (project-scoped) could never reach.
    local proj = norm_cwd(W.project())
    for _, term in pairs(terminals) do
        if term.key ~= "startpage" and in_current_project(term) then
            W.upsert_terminal({
                key = term.key,
                cmd = term.cmd,
                recipe = term.cmd,
                cwd = term.cwd,
                ws = term.ws,
                session = term.session,
                position = term.opts.position,
                title = term.opts.title,
                is_open = term.open,
            })
        end
    end
    -- Drop foreign records already polluting this project's journal.
    for _, rec in ipairs(W.journal_terminals()) do
        if rec.cwd and norm_cwd(rec.cwd) ~= proj then
            pcall(W.remove_terminal, rec.key)
        end
    end
    if last_active_id and terminals[last_active_id] then
        W.set_last_active_terminal(terminals[last_active_id].key)
    end
    W.save()
    -- Persist foreground commands/cwd for a daemon restart (machine reboot).
    D.snapshot()
end

--- Rebuild the UI registry from the journal and make termd own every
--- session. Nothing is attached/shown: C-t summons the last-active, and the
--- daemon has kept the processes alive across editor restarts.
function M.restore_session()
    local cwd = vim.fn.fnamemodify(vim.fn.getcwd(), ":p"):gsub("/+$", "")
    local home = vim.fn.fnamemodify("~", ":p"):gsub("/+$", "")
    if cwd == home or cwd == "/" then
        return
    end
    if M._restored_cwd == cwd then
        return
    end
    if config.restore == false then
        M._restored_cwd = cwd
        return
    end

    if M._restoring then
        return
    end
    W.set_project(cwd)
    if not W.has_journal() then
        return
    end
    M._restoring = true
    M._restored_cwd = cwd

    D.start()
    -- Recreate THIS project's sessions that did not survive a daemon/machine
    -- restart, re-running the captured foreground command (e.g. btop).
    D.restore("nvim-" .. vim.fn.sha256(cwd):sub(1, 8) .. "-")
    local live = D.live_sessions()
    if live == nil then
        vim.wait(300)
        live = D.live_sessions()
    end
    if live == nil then
        -- Daemon unreachable: abort without creating anything blind;
        -- unmark so the next toggle retries the whole restore.
        M._restored_cwd = nil
        M._restoring = false
        return
    end

    local seen = {}
    for _, t in pairs(terminals) do
        if in_current_project(t) then
            seen[t.key] = true
        end
    end

    local entries = W.journal_terminals()
    local restored = {}
    for _, rec in ipairs(entries) do
        local rec_proj = rec.cwd and norm_cwd(rec.cwd) or nil
        if rec_proj and rec_proj ~= norm_cwd(cwd) then
            pcall(W.remove_terminal, rec.key)
        elseif rec.key and rec.key ~= "" and not seen[rec.key] then
            local term = M.create_term(rec.cmd, {
                key = rec.key,
                cwd = rec.cwd,
                position = rec.position,
                title = rec.title,
                ws = (rec.ws ~= vim.NIL and rec.ws ~= "" and rec.ws) or nil,
            })
            term.session = rec.session or session_name(term)
            if rec.recipe and not is_shell_cmd(rec.recipe) then
                term.restore_cmd = rec.recipe
            end
            local s = live[term.session]
            term.session_alive = s ~= nil and s.alive or false
            -- A session the daemon no longer owns (old journal, natural exit)
            -- is recreated now so restore is complete, not lazy.
            if not term.session_alive then
                ensure_daemon_session(term, live)
            end
            seen[rec.key] = true
            table.insert(restored, term)
        end
    end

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
    if open_id then
        last_active_id = open_id
    end
    M._restoring = false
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
        vim.api.nvim_set_hl(0, "TerminalBarInfo", { link = "Comment" })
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

    -- The daemon keeps processes alive; persist UI state + foreground cmds.
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
            M.save_session()
        end,
        desc = "Persist terminal recipes on exit",
    })

    -- termd owns the processes; the UI journal is saved on exit. No periodic
    -- buffer snapshots, no foreground probing from the editor.
    D.start()
    live_cache = D.live_sessions() or {}

    -- Keep the winbar's running-program info fresh while floats are open
    -- (foreground changes inside shells are invisible to the editor).
    if bar_timer then
        bar_timer:stop()
        bar_timer:close()
    end
    bar_timer = (vim.uv or vim.loop).new_timer()
    bar_timer:start(
        2000,
        2000,
        vim.schedule_wrap(function()
            local any = false
            for _, t in pairs(terminals) do
                if win_valid(t.win) then
                    any = true
                    break
                end
            end
            if not any then
                for _, view in pairs(ws_views) do
                    if win_valid(view.win) then
                        any = true
                        break
                    end
                end
            end
            if any then
                fetch_live(function()
                    refresh_bars_inner()
                end)
            end
        end)
    )

    vim.api.nvim_create_user_command("TerminalHistory", function()
        M.open_history()
    end, { desc = "Open full session history as text buffer" })

    vim.api.nvim_create_user_command("TerminalDebug", function()
        local out = {
            "cwd=" .. vim.fn.getcwd(),
            "project=" .. W.project(),
            "restored_cwd=" .. tostring(M._restored_cwd),
            "bar_timer=" .. tostring(bar_timer ~= nil) .. " live_sessions=" .. tostring(vim.tbl_count(live_cache)),
        }
        for _, t in ipairs(M.list_terminals()) do
            local term = terminals[t.id]
            out[#out + 1] = string.format(
                "%s id=%d gen=%s alive=%s dead=%s open=%s attached=%s session_alive=%s session=%s exit=%s cmd=%s ws=%s",
                t.key,
                t.id,
                tostring(term and term.gen),
                tostring(t.alive),
                tostring(term and term.dead),
                tostring(t.open),
                tostring(term and term.attached),
                tostring(term and term.session_alive),
                tostring(term and term.session),
                tostring(term and term.last_exit),
                tostring(term and term.cmd),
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
vim.keymap.set("n", config.close_key, M.toggle_last_active, { desc = "Terminal: Toggle last-active" })
-- Direction per operator muscle memory: C-j goes to the PREVIOUS terminal,
-- C-k to the NEXT (dots move right on C-k). Cycling stays in normal mode.
vim.keymap.set("n", "<C-j>", M.cycle_prev, { desc = "Terminal: Prev (stay normal)" })
vim.keymap.set("n", "<C-k>", M.cycle_next, { desc = "Terminal: Next (stay normal)" })
vim.keymap.set("n", "<C-n>", function()
    M.new_term(vim.o.shell, {})
end, { desc = "Terminal: New instance" })
vim.keymap.set("n", "<C-d>", M.kill_current, { desc = "Terminal: Kill current" })
vim.keymap.set("n", "<leader>tz", M.open_primary, { desc = "Open primary terminal" })
vim.keymap.set("n", "<leader>th", function()
    M.open_history()
end, { desc = "Terminal: Full history buffer" })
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
