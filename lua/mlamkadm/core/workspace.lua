-- /lua/mlamkadm/core/workspace.lua
-- Workspace registry + project journal. PURE LUA — no external daemon.
--
-- A "workspace" is a named group of terminal instances owned by this Neovim
-- session. Terminals are native Neovim terminal buffers (see
-- mlamkadm.core.terminal); a workspace groups them and gives the group a
-- single float view whose winbar dots / <C-j>/<C-k> cycle the members.
--
-- Persistence model: the journal stores the RECIPES (cmd + cwd) of the
-- terminal instances and each workspace's linked project directory. On
-- restart the registry is rebuilt and commands are replayed on demand —
-- processes are not daemons and do not outlive the editor by design.
--
-- Linking: a workspace can be linked to a project directory. Opening Neovim
-- in that project (auto-session restore) re-opens its linked workspace.

local M = {}

-- ----------------------------------------------------------------------------
-- Configuration
-- ----------------------------------------------------------------------------
local config = {
    -- Stable identity prefix for a project's workspace namespace (not a
    -- process namespace any more — kept for journal/identity continuity).
    namespace = "nvim-",
    journal_dir = nil, -- defaults to stdpath("data") .. "/term_workspaces"
}

-- ----------------------------------------------------------------------------
-- State
-- ----------------------------------------------------------------------------
local journal_cache = nil
local journal_loaded = false
local active_ws_name = nil
-- The project this editor session owns. Sessions are project-scoped: the
-- journal path must NOT depend on the current cwd (auto-session restores can
-- change it, and a manual :cd must not relocate the terminal state).
local project_cwd = nil

local function current_project()
    return project_cwd or vim.fn.getcwd()
end

--- Switch the owned project (called by terminal restore on session load).
--- Invalidates the journal cache so reads hit the right project.
function M.set_project(cwd)
    cwd = vim.fn.fnamemodify(vim.fn.expand(cwd or vim.fn.getcwd()), ":p"):gsub("/+$", "")
    if project_cwd == cwd then
        return
    end
    project_cwd = cwd
    journal_cache = nil
    journal_loaded = false
    active_ws_name = nil
end

function M.project()
    return current_project()
end

-- ----------------------------------------------------------------------------
-- Small helpers
-- ----------------------------------------------------------------------------
local function trim(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function safe_session_name(s)
    s = (s or ""):gsub("[^%w%-]", "-"):gsub("%-+", "-"):gsub("^%-+", "")
    if s == "" then
        s = "ws"
    end
    return s
end

--- Sanitize a string for use as a terminal singleton key.
--- Truncation salts the key with a digest of the FULL command so two
--- different commands with the same 24-char prefix never collide.
local function safe_window_name(s)
    s = (s or ""):gsub("[^%w%._%-]", "-"):gsub("%-+", "-"):gsub("^%-+", "")
    if s == "" then
        s = "term"
    end
    if #s > 24 then
        return s:sub(1, 24) .. "-" .. vim.fn.sha256(s):sub(1, 5)
    end
    return s:sub(1, 24)
end

--- Project-unique identity for a workspace (stable across restarts).
function M.project_session_name(ws_name)
    local cwd = vim.fn.getcwd()
    local proj = vim.fn.fnamemodify(cwd, ":t")
    if proj == "" then
        proj = "home"
    end
    proj = safe_session_name(proj)
    local hash = vim.fn.sha256(cwd):sub(1, 8)
    local base = config.namespace .. proj .. "-" .. hash
    ws_name = safe_session_name(ws_name or "")
    if ws_name == "" or ws_name == "primary" then
        return base
    end
    return base .. "-" .. ws_name
end

--- Stable identity for a terminal instance key within this project.
function M.terminal_session_name(key)
    local cwd = vim.fn.getcwd()
    local proj = vim.fn.fnamemodify(cwd, ":t")
    if proj == "" then
        proj = "home"
    end
    proj = safe_session_name(proj)
    local hash = vim.fn.sha256(cwd):sub(1, 8)
    return config.namespace .. proj .. "-" .. hash .. "-term-" .. safe_session_name(key)
end

-- ----------------------------------------------------------------------------
-- Journal (persistence)
-- ----------------------------------------------------------------------------
local function journal_dir()
    return config.journal_dir or (vim.fn.stdpath("data") .. "/term_workspaces")
end

local function project_key()
    return vim.fn.sha256(current_project()):sub(1, 8)
end

local function journal_path()
    return journal_dir() .. "/" .. project_key() .. ".json"
end

--- Does this project already have terminal state on disk?
function M.has_journal()
    local f = io.open(journal_path(), "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function legacy_paths()
    local old_dir = vim.fn.stdpath("data") .. "/term_sessions"
    local encoded = vim.fn.getcwd():gsub("/", "%%") .. ".json"
    return {
        old_dir .. "/" .. encoded,
        vim.fn.stdpath("data") .. "/terminal_session.json",
    }
end

local function default_journal()
    return {
        version = 4,
        cwd = current_project(),
        terminals = {},
        last_active_terminal = nil,
        tui_cmds = {},
        last_active = "primary",
        workspaces = {},
    }
end

local function ensure_journal_dir()
    local d = journal_dir()
    if vim.fn.isdirectory(d) == 0 then
        vim.fn.mkdir(d, "p")
    end
end

--- One-shot migration from old journals (zellij/tmux eras). Terminal
--- entries are preserved as recipes; workspace entries are reduced to their
--- names + linked cwd. Old files are kept as .bak.
local function migrate_legacy()
    local j = default_journal()
    local seen_keys = {}
    for _, path in ipairs(legacy_paths()) do
        local f = io.open(path, "r")
        if f then
            local content = f:read("*a")
            f:close()
            local ok, decoded = pcall(vim.json.decode, content)
            if ok and type(decoded) == "table" then
                local entries = decoded.terminals or decoded
                if type(entries) == "table" then
                    for _, e in ipairs(entries) do
                        if type(e) == "table" and e.cmd and e.cmd ~= "" and not vim.startswith(e.cmd, "zellij") then
                            local key = safe_window_name(e.cmd)
                            if not seen_keys[key] then
                                seen_keys[key] = true
                                table.insert(j.terminals, {
                                    key = key,
                                    cmd = e.cmd,
                                    recipe = e.recipe,
                                    cwd = e.cwd or vim.fn.getcwd(),
                                    position = (type(e.opts) == "table" and e.opts.position) or nil,
                                    title = e.title,
                                    ws = nil,
                                    is_open = e.is_open == true,
                                })
                            end
                        end
                    end
                end
            end
            pcall(os.rename, path, path .. ".bak")
        end
    end
    return j
end

--- v3 (tmux workspace) journal -> v4:
---   * workspaces[i].terms (tmux windows) become terminal records (ws=name)
---   * workspaces[i].terms is dropped
local function migrate_v3(decoded)
    local out = default_journal()
    out.cwd = decoded.cwd or out.cwd
    out.last_active = decoded.last_active or "primary"
    out.last_active_terminal = decoded.last_active_terminal
    out.tui_cmds = decoded.tui_cmds or {}

    -- Existing flat terminal records stay valid; add the new fields.
    for _, t in ipairs(decoded.terminals or {}) do
        if type(t) == "table" and t.key and t.key ~= "" then
            table.insert(out.terminals, {
                key = t.key,
                cmd = t.cmd or vim.o.shell,
                recipe = t.recipe,
                cwd = t.cwd,
                position = t.position,
                title = t.title,
                ws = t.ws,
                is_open = t.is_open == true,
            })
        end
    end

    local seen = {}
    for _, t in ipairs(out.terminals) do
        seen[t.key] = true
    end

    for _, ws in ipairs(decoded.workspaces or {}) do
        if type(ws) == "table" and ws.name then
            table.insert(out.workspaces, {
                name = ws.name,
                session = ws.session or M.project_session_name(ws.name),
                linked_cwd = ws.linked_cwd,
            })
            for _, w in ipairs(ws.terms or {}) do
                if type(w) == "table" and w.name then
                    local key = w.name
                    if not seen[key] then
                        seen[key] = true
                        table.insert(out.terminals, {
                            key = key,
                            cmd = (w.cmd and w.cmd ~= "" and w.cmd) or vim.o.shell,
                            recipe = w.recipe,
                            cwd = w.cwd,
                            ws = ws.name,
                            is_open = false,
                        })
                    end
                end
            end
        end
    end
    return out
end

local J = {}

function J.load()
    if journal_loaded then
        return journal_cache
    end
    journal_loaded = true
    ensure_journal_dir()
    local path = journal_path()
    local f = io.open(path, "r")
    if not f then
        journal_cache = migrate_legacy()
        J.save(journal_cache)
        return journal_cache
    end
    local content = f:read("*a")
    f:close()
    local ok, decoded = pcall(vim.json.decode, content)
    if not ok or type(decoded) ~= "table" then
        journal_cache = migrate_legacy()
        J.save(journal_cache)
        return journal_cache
    end
    if not decoded.workspaces then
        journal_cache = migrate_legacy()
        J.save(journal_cache)
        return journal_cache
    end
    if (decoded.version or 0) < 4 then
        decoded = migrate_v3(decoded)
    end
    decoded.terminals = decoded.terminals or {}
    decoded.tui_cmds = decoded.tui_cmds or {}
    decoded.last_active = decoded.last_active or "primary"
    decoded.cwd = decoded.cwd or current_project()
    -- Every workspace record must exist implicitly; terminals referencing an
    -- unknown workspace still work (they just have no group view).
    journal_cache = decoded
    return journal_cache
end

function J.save(data)
    journal_cache = data
    journal_loaded = true
    ensure_journal_dir()
    local path = journal_path()
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then
        return false
    end
    f:write(vim.json.encode(data))
    f:close()
    return os.rename(tmp, path)
end

local function find_ws(j, name)
    for _, ws in ipairs(j.workspaces) do
        if ws.name == name then
            return ws
        end
    end
    return nil
end

-- ----------------------------------------------------------------------------
-- Terminal registry bridge (lazy require: terminal.lua requires this module)
-- ----------------------------------------------------------------------------
local T = nil
local function termmod()
    if not T then
        T = require("mlamkadm.core.terminal")
    end
    return T
end

-- ----------------------------------------------------------------------------
-- Workspace operations
-- ----------------------------------------------------------------------------

--- Ensure the workspace record exists. Nothing is spawned here: spawning is
--- owned by the terminal registry (lazy, on show).
function M.ensure(name)
    local j = J.load()
    local ws = find_ws(j, name)
    if not ws then
        ws = {
            name = name,
            session = M.project_session_name(name),
            linked_cwd = nil,
        }
        table.insert(j.workspaces, ws)
        J.save(j)
    end
    active_ws_name = ws.name
    return ws
end

--- All workspaces for this project. Each entry:
--- { name, session, live, n_windows, cwd, linked_cwd }
function M.list()
    local j = J.load()
    local out = {}
    local seen = {}
    for _, ws in ipairs(j.workspaces) do
        local terms = termmod().workspace_terms(ws.name)
        table.insert(out, {
            name = ws.name,
            session = ws.session,
            live = #terms > 0,
            n_windows = #terms,
            linked_cwd = ws.linked_cwd,
        })
        seen[ws.name] = true
    end
    -- Workspaces that exist only in the live registry (e.g. created before a
    -- journal write) are surfaced too.
    for _, name in ipairs(termmod().workspace_names()) do
        if not seen[name] then
            table.insert(out, {
                name = name,
                session = M.project_session_name(name),
                live = true,
                n_windows = #termmod().workspace_terms(name),
            })
        end
    end
    table.sort(out, function(a, b)
        return a.name < b.name
    end)
    return out
end

--- Windows (terminal instances) of a workspace, live truth.
--- Entry shape: { name, active, cmd, cwd, recipe, open }
function M.windows(ws_name)
    return termmod().workspace_terms(ws_name)
end

--- Open (or focus) a terminal in a workspace. With opts.once a fresh
--- instance is always created; otherwise an existing singleton key is reused.
--- @return { name = key, created = bool } or nil
function M.open_window(ws_name, cmd, opts)
    opts = opts or {}
    M.ensure(ws_name)
    cmd = cmd or vim.o.shell
    local r = termmod().open_in_workspace(ws_name, cmd, opts)
    if r then
        M.save()
    end
    return r
end

--- Cycle the workspace's active terminal (forward/backward).
function M.cycle(ws_name, dir)
    return termmod().cycle_workspace(ws_name, dir)
end

--- Kill one terminal instance of a workspace.
function M.kill_window(ws_name, win_name)
    local term = termmod().find_by_key(win_name)
    if not term then
        return false
    end
    termmod().kill_term(term.id)
    M.save()
    return #termmod().workspace_terms(ws_name) == 0
end

--- Kill a workspace: every terminal in the group dies, record removed.
function M.remove(ws_name)
    local swept = termmod().kill_workspace_terminals(ws_name)
    local j = J.load()
    local kept = {}
    for _, w in ipairs(j.workspaces) do
        if w.name ~= ws_name then
            table.insert(kept, w)
        end
    end
    j.workspaces = kept
    if active_ws_name == ws_name then
        active_ws_name = kept[1] and kept[1].name or nil
    end
    if j.last_active == ws_name then
        j.last_active = kept[1] and kept[1].name or nil
    end
    J.save(j)
    return swept
end

--- Kill every workspace of this project (and their terminals).
function M.kill_all(opts)
    opts = opts or {}
    local n = 0
    local j = J.load()
    for _, ws in ipairs(vim.list_extend({}, j.workspaces)) do
        n = n + M.remove(ws.name)
    end
    if opts.all then
        local dir = journal_dir()
        for _, f in ipairs(vim.fn.readdir(dir) or {}) do
            if vim.endswith(f, ".json") then
                pcall(os.remove, dir .. "/" .. f)
            end
        end
    else
        pcall(os.remove, journal_path())
    end
    journal_cache = nil
    journal_loaded = false
    active_ws_name = nil
    return n
end

--- Rebuild the workspace registry from the journal. No processes are
--- started; terminals spawn lazily when shown, or eagerly by the caller.
function M.resurrect()
    local j = J.load()
    local target = j.last_active or "primary"
    if not find_ws(j, target) and #j.workspaces > 0 then
        target = j.workspaces[1].name
    end
    active_ws_name = target
    return M.ensure(target)
end

function M.active()
    return M.ensure(active_ws_name or J.load().last_active or "primary")
end

function M.active_name()
    return M.active().name
end

function M.set_active(name)
    active_ws_name = name
    local j = J.load()
    j.last_active = name
    J.save(j)
end

--- Peek at a workspace record without creating anything.
function M.lookup(ws_name)
    local ws = find_ws(J.load(), ws_name)
    if not ws then
        return nil
    end
    return {
        name = ws.name,
        session = ws.session,
        live = #termmod().workspace_terms(ws.name) > 0,
        linked_cwd = ws.linked_cwd,
    }
end

function M.session_of(ws_name)
    return (M.ensure(ws_name)).session
end

--- Number of live workspaces (statusline widget).
function M.live_session_count()
    local n = 0
    for _, ws in ipairs(J.load().workspaces) do
        if #termmod().workspace_terms(ws.name) > 0 then
            n = n + 1
        end
    end
    return n
end

--- Compatibility: the old tmux-facing code asked for "project sessions".
--- Returns the workspace names (identity strings) that currently have live
--- terminals, so dashboards/widgets keep working.
function M.project_sessions()
    local out = {}
    for _, ws in ipairs(J.load().workspaces) do
        if #termmod().workspace_terms(ws.name) > 0 then
            table.insert(out, ws.session)
        end
    end
    return out
end

-- ----------------------------------------------------------------------------
-- Linking (workspace <-> project directory / nvim session)
-- ----------------------------------------------------------------------------

--- Link a workspace to a project directory. Opening Neovim there later
--- resolves this workspace via M.linked_for_cwd().
function M.link(ws_name, dir)
    local ws = M.ensure(ws_name)
    local abs = vim.fn.fnamemodify(vim.fn.expand(dir or vim.fn.getcwd()), ":p")
    abs = abs:gsub("/+$", "")
    ws.linked_cwd = abs
    ws.session = M.project_session_name(ws_name)
    J.save(J.load())
    return abs
end

function M.unlink(ws_name)
    local ws = find_ws(J.load(), ws_name)
    if not ws then
        return false
    end
    ws.linked_cwd = nil
    J.save(J.load())
    return true
end

--- Resolve the workspace linked to (or best covering) a directory.
--- Longest prefix wins; nil when nothing is linked.
function M.linked_for_cwd(dir)
    dir = vim.fn.fnamemodify(vim.fn.expand(dir or vim.fn.getcwd()), ":p"):gsub("/+$", "")
    local best, best_len = nil, -1
    for _, ws in ipairs(J.load().workspaces) do
        local link = ws.linked_cwd
        if link and link ~= "" then
            local hit = dir == link or vim.startswith(dir .. "/", link .. "/")
            if hit and #link > best_len then
                best, best_len = ws.name, #link
            end
        end
    end
    return best
end

--- Open the workspace linked to the current directory (if any).
function M.open_linked()
    local name = M.linked_for_cwd(vim.fn.getcwd())
    if not name then
        return nil
    end
    termmod().open_workspace(name)
    return name
end

-- ----------------------------------------------------------------------------
-- Flat terminal records in the journal
-- ----------------------------------------------------------------------------
function M.get_terminal(key)
    local j = J.load()
    for _, t in ipairs(j.terminals) do
        if t.key == key then
            return t
        end
    end
    return nil
end

function M.upsert_terminal(rec)
    local j = J.load()
    local found = false
    for i, t in ipairs(j.terminals) do
        if t.key == rec.key then
            j.terminals[i] = rec
            found = true
            break
        end
    end
    if not found then
        table.insert(j.terminals, rec)
    end
    J.save(j)
end

function M.remove_terminal(key)
    local j = J.load()
    local kept = {}
    for _, t in ipairs(j.terminals) do
        if t.key ~= key then
            table.insert(kept, t)
        end
    end
    j.terminals = kept
    if j.last_active_terminal == key then
        j.last_active_terminal = kept[1] and kept[1].key or nil
    end
    J.save(j)
end

function M.set_last_active_terminal(key)
    local j = J.load()
    j.last_active_terminal = key
    J.save(j)
end

function M.journal_terminals()
    local out = vim.list_extend({}, J.load().terminals)
    table.sort(out, function(a, b)
        return (a.key or "") < (b.key or "")
    end)
    return out
end

function M.last_active_terminal()
    return J.load().last_active_terminal
end

function M.get_tui_cmd(name)
    return (J.load().tui_cmds or {})[name]
end

function M.set_tui_cmd(name, cmd)
    local j = J.load()
    j.tui_cmds = j.tui_cmds or {}
    j.tui_cmds[name] = cmd
    J.save(j)
end

--- On-disk scrollback snapshot path for a terminal instance.
--- Keyed by the terminal's OWN project cwd (not the current cwd), because
--- save_session may run after the user changed directory.
function M.history_path(cwd, key)
    local dir = journal_dir() .. "/history/" .. vim.fn.sha256(cwd or vim.fn.getcwd()):sub(1, 8)
    if vim.fn.isdirectory(dir) == 0 then
        vim.fn.mkdir(dir, "p")
    end
    return dir .. "/" .. safe_window_name(key) .. ".history"
end

--- Persist the current truth (called by terminal.save_session).
function M.save()
    local j = J.load()
    j.cwd = current_project()
    j.last_active = active_ws_name or j.last_active or "primary"
    J.save(j)
end

-- ----------------------------------------------------------------------------
-- Picker (telescope, lazy-required)
-- ----------------------------------------------------------------------------
function M.portrait_picker(title, results, entry_maker, on_select)
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")

    pickers
        .new({}, {
            prompt_title = title,
            finder = finders.new_table({
                results = results,
                entry_maker = entry_maker,
            }),
            sorter = conf.generic_sorter({}),
            attach_mappings = function(prompt_bufnr, _map)
                actions.select_default:replace(function()
                    actions.close(prompt_bufnr)
                    local selection = action_state.get_selected_entry()
                    if selection then
                        on_select(selection.value)
                    end
                end)
                return true
            end,
        })
        :find()
end

function M.pick_workspace(on_select)
    local list = M.list()
    M.portrait_picker("Workspaces", list, function(entry)
        local link = entry.linked_cwd and (" → " .. vim.fn.fnamemodify(entry.linked_cwd, ":~")) or ""
        return {
            value = entry.name,
            display = string.format(
                "%s %-14s %s%s",
                entry.live and "●" or "○",
                entry.name,
                entry.n_windows .. " term" .. (entry.n_windows == 1 and "" or "s"),
                link
            ),
            ordinal = entry.name .. " " .. (entry.linked_cwd or ""),
        }
    end, on_select)
end

-- ----------------------------------------------------------------------------
-- Setup
-- ----------------------------------------------------------------------------
function M.setup(opts)
    config = vim.tbl_deep_extend("force", config, opts or {})
end

M._safe_window_name = safe_window_name
M._journal_path = journal_path
M._trim = trim

return M
