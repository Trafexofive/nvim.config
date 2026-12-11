-- User settings: persistent store + TUI page.
--
-- One source of truth for operator preferences that used to be hardcoded
-- across options.lua / terminal.lua / core/init.lua. Values are persisted
-- as JSON under stdpath('state')/mlamkadm/settings.json and applied live
-- where possible (editor options, terminal geometry, LSP idle timeout,
-- pum/winblend). The theme picker delegates to core.theme, which persists
-- its own choice.
--
-- Usage:
--   :Settings        or   <leader>st
--   require("mlamkadm.core.settings").get("editor.scrolloff")

local M = {}

local STATE_DIR = vim.fn.stdpath("state") .. "/mlamkadm"
local STATE_FILE = STATE_DIR .. "/settings.json"

-- ----------------------------------------------------------------------------
-- Defaults (mirror the historical hardcoded values in options.lua etc.)
-- ----------------------------------------------------------------------------
M.defaults = {
    terminal = {
        style = "floating", -- floating | fullscreen | bottom | right | left
        width = 0.9, -- float/anchored width fraction
        height = 0.85, -- float/anchored height fraction
        border = "none", -- none | single | rounded | double | solid | shadow
        position = "center", -- floating only: center | left | right
        winblend = 0,
        scrollback = 100000, -- applies to newly spawned terminals
    },
    editor = {
        number = true,
        relativenumber = true,
        cursorline = true,
        wrap = true,
        spell = false,
        list = true,
        hlsearch = true,
        signcolumn = "yes", -- yes | no | auto | number
        clipboard = "unnamedplus", -- unnamedplus | unnamed | (empty = default)
        scrolloff = 8,
        sidescrolloff = 8,
        updatetime = 250,
        timeoutlen = 300,
        inccommand = "split", -- split | nosplit
    },
    appearance = {
        pumblend = 10,
        winblend = 10,
    },
    lsp = {
        idle_min = 20,
        check_sec = 30,
    },
}

M.data = vim.deepcopy(M.defaults)
M._loaded = false

-- ----------------------------------------------------------------------------
-- Persistence
-- ----------------------------------------------------------------------------
local function load()
    local f = io.open(STATE_FILE, "r")
    if not f then
        return
    end
    local raw = f:read("*a")
    f:close()
    local ok, decoded = pcall(vim.fn.json_decode, raw)
    if ok and type(decoded) == "table" and type(decoded.values) == "table" then
        M.data = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), decoded.values)
    end
end

function M.save()
    vim.fn.mkdir(STATE_DIR, "p")
    local payload = vim.fn.json_encode({ version = 1, values = M.data })
    local tmp = STATE_FILE .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then
        vim.notify("settings: cannot write " .. tmp, vim.log.levels.ERROR)
        return false
    end
    f:write(payload)
    f:close()
    os.rename(tmp, STATE_FILE)
    return true
end

function M.state_file()
    return STATE_FILE
end

-- ----------------------------------------------------------------------------
-- Accessors (dot paths: "editor.scrolloff")
-- ----------------------------------------------------------------------------
local function split_path(path)
    local parts = {}
    for p in path:gmatch("[^.]+") do
        table.insert(parts, p)
    end
    return parts
end

function M.get(path)
    local cur = M.data
    for _, p in ipairs(split_path(path)) do
        if type(cur) ~= "table" then
            return nil
        end
        cur = cur[p]
    end
    return cur
end

function M.default_for(path)
    local cur = M.defaults
    for _, p in ipairs(split_path(path)) do
        if type(cur) ~= "table" then
            return nil
        end
        cur = cur[p]
    end
    return cur
end

---@return table terminal section (consumed by core.terminal at load)
function M.terminal_config()
    return vim.deepcopy(M.data.terminal)
end

-- ----------------------------------------------------------------------------
-- Live application
-- ----------------------------------------------------------------------------
function M.apply_editor()
    local e = M.data.editor
    vim.opt.number = e.number
    vim.opt.relativenumber = e.relativenumber
    vim.opt.cursorline = e.cursorline
    vim.opt.wrap = e.wrap
    vim.opt.spell = e.spell
    vim.opt.list = e.list
    vim.opt.hlsearch = e.hlsearch
    vim.opt.signcolumn = e.signcolumn
    vim.opt.clipboard = e.clipboard
    vim.opt.scrolloff = e.scrolloff
    vim.opt.sidescrolloff = e.sidescrolloff
    vim.opt.updatetime = e.updatetime
    vim.opt.timeoutlen = e.timeoutlen
    vim.opt.inccommand = e.inccommand
    vim.o.pumblend = M.data.appearance.pumblend
    vim.o.winblend = M.data.appearance.winblend
end

function M.apply_terminal()
    local ok, term = pcall(require, "mlamkadm.core.terminal")
    if ok and term.apply_settings then
        term.apply_settings(M.terminal_config())
    end
end

function M.apply_lsp()
    local ok, idle = pcall(require, "mlamkadm.utils.lsp_idle")
    if ok and idle.setup then
        -- setup() is idempotent (clears its augroup + timer first).
        idle.setup({ idle_min = M.data.lsp.idle_min, check_sec = M.data.lsp.check_sec })
    end
end

function M.apply_all()
    M.apply_editor()
    M.apply_terminal()
    M.apply_lsp()
end

local SECTION_APPLY = {
    terminal = M.apply_terminal,
    editor = M.apply_editor,
    appearance = M.apply_editor,
    lsp = M.apply_lsp,
}

--- Set a dot-path value, persist, and apply its section live.
function M.set(path, value)
    local parts = split_path(path)
    local cur = M.data
    for i = 1, #parts - 1 do
        cur = cur[parts[i]]
        if type(cur) ~= "table" then
            return false
        end
    end
    cur[parts[#parts]] = value
    M.save()
    local apply = SECTION_APPLY[parts[1]]
    if apply then
        apply()
    end
    return true
end

function M.reset(path)
    return M.set(path, vim.deepcopy(M.default_for(path)))
end

-- ----------------------------------------------------------------------------
-- Schema (ordered, drives the TUI)
-- ----------------------------------------------------------------------------
-- Item: {key, label, type="bool"|"enum"|"number"|"percent", values?, min?, max?, step?, hint?}
-- Special item: theme=true (delegates to core.theme, not stored here).
local function theme_values()
    local ok, theme = pcall(require, "mlamkadm.core.theme")
    if ok and theme.get_themes then
        local ok2, list = pcall(theme.get_themes)
        if ok2 and type(list) == "table" and #list > 0 then
            return list
        end
    end
    return { "gruvbox" }
end

local function schema()
    return {
        {
            cat = "Terminal",
            section = "terminal",
            items = {
                {
                    key = "style",
                    label = "Popup style",
                    type = "enum",
                    values = { "floating", "fullscreen", "bottom", "right", "left" },
                },
                { key = "width", label = "Width", type = "percent", hint = "floating / right / left" },
                { key = "height", label = "Height", type = "percent", hint = "floating / bottom" },
                {
                    key = "border",
                    label = "Border",
                    type = "enum",
                    values = { "none", "single", "rounded", "double", "solid", "shadow" },
                    hint = "not in fullscreen",
                },
                {
                    key = "position",
                    label = "Float position",
                    type = "enum",
                    values = { "center", "left", "right" },
                    hint = "floating only",
                },
                { key = "winblend", label = "Transparency", type = "number", min = 0, max = 100, step = 5 },
                {
                    key = "scrollback",
                    label = "Scrollback lines",
                    type = "number",
                    min = 1000,
                    max = 1000000,
                    step = 10000,
                    hint = "new terminals",
                },
            },
        },
        {
            cat = "Editor",
            section = "editor",
            items = {
                { key = "number", label = "Line numbers", type = "bool" },
                { key = "relativenumber", label = "Relative numbers", type = "bool" },
                { key = "cursorline", label = "Cursorline", type = "bool" },
                { key = "wrap", label = "Wrap lines", type = "bool" },
                { key = "spell", label = "Spellcheck", type = "bool" },
                { key = "list", label = "Show invisibles", type = "bool" },
                { key = "hlsearch", label = "Highlight search", type = "bool" },
                {
                    key = "signcolumn",
                    label = "Sign column",
                    type = "enum",
                    values = { "yes", "no", "auto", "number" },
                },
                {
                    key = "clipboard",
                    label = "Clipboard",
                    type = "enum",
                    values = { "unnamedplus", "unnamed", "" },
                    fmt = function(v)
                        return v == "" and "(default)" or v
                    end,
                },
                { key = "scrolloff", label = "Scroll offset", type = "number", min = 0, max = 100, step = 1 },
                { key = "sidescrolloff", label = "Side scroll offset", type = "number", min = 0, max = 100, step = 1 },
                { key = "updatetime", label = "Update time (ms)", type = "number", min = 50, max = 2000, step = 50 },
                { key = "timeoutlen", label = "Key timeout (ms)", type = "number", min = 50, max = 2000, step = 50 },
                { key = "inccommand", label = "Live substitution", type = "enum", values = { "split", "nosplit" } },
            },
        },
        {
            cat = "Appearance",
            section = "appearance",
            items = {
                { key = "__theme", label = "Theme", type = "theme", theme = true },
                { key = "pumblend", label = "Popup transparency", type = "number", min = 0, max = 100, step = 5 },
                { key = "winblend", label = "Window transparency", type = "number", min = 0, max = 100, step = 5 },
            },
        },
        {
            cat = "LSP",
            section = "lsp",
            items = {
                {
                    key = "idle_min",
                    label = "Idle release (min)",
                    type = "number",
                    min = 1,
                    max = 240,
                    step = 1,
                    hint = "heavy servers: clangd/pyright/jdtls/rust",
                },
                { key = "check_sec", label = "Idle check (sec)", type = "number", min = 5, max = 600, step = 5 },
            },
        },
    }
end

-- ----------------------------------------------------------------------------
-- TUI
-- ----------------------------------------------------------------------------
local ui_state = nil

local function item_value(item, section)
    if item.theme then
        local ok, theme = pcall(require, "mlamkadm.core.theme")
        if ok and theme.get_current_theme then
            return theme.get_current_theme()
        end
        return "?"
    end
    return M.get(section .. "." .. item.key)
end

local function item_default(item, section)
    if item.theme then
        return "gruvbox"
    end
    return M.default_for(section .. "." .. item.key)
end

local function format_value(item, section)
    local v = item_value(item, section)
    if item.fmt then
        return item.fmt(v)
    end
    if item.type == "bool" then
        return v and "on" or "off"
    elseif item.type == "percent" then
        return string.format("%d%%", math.floor(v * 100 + 0.5))
    end
    return tostring(v)
end

local function is_modified(item, section)
    return not vim.deep_equal(item_value(item, section), item_default(item, section))
end

local function render(st)
    local cats = st.cats
    local cat = cats[st.cat_idx]
    local items = cat.items
    local left_w = 14
    local label_w = 24

    local lines = {}
    local hl = {} -- {row(1-based), col0, col1, group}
    lines[#lines + 1] = string.format("  Settings  %s", STATE_FILE)
    hl[#hl + 1] = { 1, 0, -1, "Comment" }
    lines[#lines + 1] = ""

    local rows = math.max(#cats, #items)
    for i = 1, rows do
        local left = ""
        if cats[i] then
            local mark = (st.focus == "cat" and i == st.cat_idx) and "▸ " or "  "
            left = mark .. cats[i].cat
        end
        local item_str = ""
        local item = items[i]
        if item then
            local mark = (st.focus == "items" and i == st.item_idx) and "▸ " or "  "
            local dot = is_modified(item, cat.section) and " ●" or ""
            local hint = item.hint and ("  (" .. item.hint .. ")") or ""
            item_str = string.format(
                "%s%-" .. label_w .. "s %s%s%s",
                mark,
                item.label,
                format_value(item, cat.section),
                dot,
                hint
            )
            if st.focus == "items" and i == st.item_idx then
                hl[#hl + 1] = { i + 2, left_w + 3, -1, "CursorLine" }
            end
        end
        if st.focus == "cat" and cats[i] and i == st.cat_idx then
            hl[#hl + 1] = { i + 2, 0, left_w, "PmenuSel" }
        end
        lines[#lines + 1] = string.format(" %-" .. left_w .. "s │ %s", left, item_str)
    end

    lines[#lines + 1] = ""
    lines[#lines + 1] = st.focus == "cat" and "  Tab/l/→ items · j/k category · q/Esc close"
        or "  j/k move · h/l or Enter change · e type value · r reset · Tab categories · q/Esc close"
    hl[#hl + 1] = { #lines, 0, -1, "Comment" }

    vim.bo[st.buf].modifiable = true
    vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
    vim.bo[st.buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(st.buf, st.ns, 0, -1)
    for _, h in ipairs(hl) do
        local row = h[1] - 1
        local len = #lines[h[1]]
        local col1 = h[3] == -1 and len or math.min(h[3], len)
        pcall(vim.api.nvim_buf_set_extmark, st.buf, st.ns, row, h[2], {
            end_col = col1,
            hl_group = h[4],
            priority = 10,
        })
    end

    -- Cursor follows focus.
    local crow, ccol
    if st.focus == "cat" then
        crow, ccol = st.cat_idx + 2, 1
    else
        crow, ccol = st.item_idx + 2, left_w + 4
    end
    crow = math.max(1, math.min(crow, #lines))
    pcall(vim.api.nvim_win_set_cursor, st.win, { crow, ccol })
end

local function adjust(st, dir)
    local cat = st.cats[st.cat_idx]
    local item = cat.items[st.item_idx]
    if not item then
        return
    end
    if item.theme then
        local values = theme_values()
        local cur = item_value(item, cat.section)
        local idx = 1
        for i, v in ipairs(values) do
            if v == cur then
                idx = i
            end
        end
        local nv = values[((idx - 1 + dir) % #values) + 1]
        local ok, theme = pcall(require, "mlamkadm.core.theme")
        if ok then
            local applied, err = theme.apply_theme(nv)
            if not applied then
                vim.notify("theme: " .. tostring(err), vim.log.levels.ERROR)
            end
        end
        return
    end
    local path = cat.section .. "." .. item.key
    local cur = M.get(path)
    local nv
    if item.type == "bool" then
        nv = not cur
    elseif item.type == "enum" then
        local idx = 1
        for i, v in ipairs(item.values) do
            if v == cur then
                idx = i
            end
        end
        nv = item.values[((idx - 1 + dir) % #item.values) + 1]
    elseif item.type == "percent" then
        local step = item.step or 0.05
        nv = math.max(0.1, math.min(1.0, cur + dir * step))
        nv = math.floor(nv * 100 + 0.5) / 100
    elseif item.type == "number" then
        local step = item.step or 1
        nv = cur + dir * step
        if item.min then
            nv = math.max(item.min, nv)
        end
        if item.max then
            nv = math.min(item.max, nv)
        end
    end
    if nv ~= nil and nv ~= cur then
        M.set(path, nv)
    end
end

local function edit_value(st)
    local cat = st.cats[st.cat_idx]
    local item = cat.items[st.item_idx]
    if not item or item.theme then
        return
    end
    local path = cat.section .. "." .. item.key
    local cur = format_value(item, cat.section):gsub("%%$", "")
    vim.ui.input({ prompt = item.label .. " [" .. cur .. "]: " }, function(input)
        if not input or input == "" then
            return
        end
        local nv
        if item.type == "bool" then
            nv = input == "on" or input == "true" or input == "1"
        elseif item.type == "enum" then
            for _, v in ipairs(item.values) do
                if v == input then
                    nv = v
                end
            end
            if nv == nil then
                -- allow index entry
                local idx = tonumber(input)
                nv = idx and item.values[idx] or nil
            end
        elseif item.type == "percent" then
            local n = tonumber(input)
            if n then
                nv = math.max(0.1, math.min(1.0, n / 100))
            end
        elseif item.type == "number" then
            nv = tonumber(input)
            if nv and item.min then
                nv = math.max(item.min, nv)
            end
            if nv and item.max then
                nv = math.min(item.max, nv)
            end
        end
        if nv ~= nil then
            M.set(path, nv)
        else
            vim.notify("settings: invalid value '" .. input .. "'", vim.log.levels.WARN)
        end
        if ui_state then
            render(ui_state)
        end
    end)
end

local function close_ui()
    if ui_state and vim.api.nvim_win_is_valid(ui_state.win) then
        vim.api.nvim_win_close(ui_state.win, true)
    end
    if ui_state and vim.api.nvim_buf_is_valid(ui_state.buf) then
        pcall(vim.api.nvim_buf_delete, ui_state.buf, { force = true })
    end
    ui_state = nil
end

function M.open()
    if ui_state then
        vim.api.nvim_set_current_win(ui_state.win)
        return
    end
    local st = {
        cats = schema(),
        cat_idx = 1,
        item_idx = 1,
        focus = "cat",
        ns = vim.api.nvim_create_namespace("mlamkadm_settings"),
    }
    local width = math.min(104, vim.o.columns - 4)
    local rows = math.max(#st.cats, #st.cats[1].items) + 6
    local height = math.min(rows, vim.o.lines - 4)
    st.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[st.buf].buftype = "nofile"
    vim.bo[st.buf].bufhidden = "wipe"
    vim.bo[st.buf].swapfile = false
    vim.bo[st.buf].filetype = "mlamkadm-settings"
    st.win = vim.api.nvim_open_win(st.buf, true, {
        relative = "editor",
        width = width,
        height = height,
        row = math.floor((vim.o.lines - height) / 2),
        col = math.floor((vim.o.columns - width) / 2),
        border = "rounded",
        title = " Settings ",
        title_pos = "center",
        style = "minimal",
        zindex = 60,
    })
    vim.wo[st.win].winblend = 0
    vim.wo[st.win].wrap = false
    vim.wo[st.win].number = false
    vim.wo[st.win].relativenumber = false
    vim.wo[st.win].signcolumn = "no"
    ui_state = st
    render(st)

    local function map(lhs, fn)
        vim.keymap.set("n", lhs, fn, { buffer = st.buf, nowait = true, silent = true })
    end
    local function clamp_items()
        st.item_idx = math.max(1, math.min(st.item_idx, #st.cats[st.cat_idx].items))
    end
    map("q", close_ui)
    map("<Esc>", close_ui)
    map("<Tab>", function()
        st.focus = st.focus == "cat" and "items" or "cat"
        render(st)
    end)
    map("<S-Tab>", function()
        st.focus = st.focus == "cat" and "items" or "cat"
        render(st)
    end)
    map("j", function()
        if st.focus == "cat" then
            st.cat_idx = math.min(#st.cats, st.cat_idx + 1)
            st.item_idx = 1
        else
            st.item_idx = st.item_idx + 1
            clamp_items()
        end
        render(st)
    end)
    map("k", function()
        if st.focus == "cat" then
            st.cat_idx = math.max(1, st.cat_idx - 1)
            st.item_idx = 1
        else
            st.item_idx = st.item_idx - 1
            clamp_items()
        end
        render(st)
    end)
    map("l", function()
        if st.focus == "cat" then
            st.focus = "items"
        else
            adjust(st, 1)
        end
        render(st)
    end)
    map("<Right>", function()
        if st.focus == "items" then
            adjust(st, 1)
            render(st)
        else
            st.focus = "items"
            render(st)
        end
    end)
    map("h", function()
        if st.focus == "items" then
            adjust(st, -1)
            render(st)
        end
    end)
    map("<Left>", function()
        if st.focus == "items" then
            adjust(st, -1)
            render(st)
        end
    end)
    map("<CR>", function()
        if st.focus == "cat" then
            st.focus = "items"
        else
            adjust(st, 1)
        end
        render(st)
    end)
    map("<Space>", function()
        if st.focus == "items" then
            adjust(st, 1)
            render(st)
        end
    end)
    map("e", function()
        if st.focus == "items" then
            edit_value(st)
        end
    end)
    map("r", function()
        if st.focus ~= "items" then
            return
        end
        local cat = st.cats[st.cat_idx]
        local item = cat.items[st.item_idx]
        if item.theme then
            local ok, theme = pcall(require, "mlamkadm.core.theme")
            if ok then
                theme.apply_theme("gruvbox")
            end
        else
            M.reset(cat.section .. "." .. item.key)
        end
        render(st)
    end)
    vim.api.nvim_create_autocmd("VimResized", {
        buffer = st.buf,
        callback = function()
            render(st)
        end,
    })
end

-- ----------------------------------------------------------------------------
-- Setup
-- ----------------------------------------------------------------------------
function M.setup()
    if M._loaded then
        return
    end
    M._loaded = true
    load()
    M.apply_editor()
    vim.api.nvim_create_user_command("Settings", function()
        M.open()
    end, { desc = "Open settings TUI" })
    vim.keymap.set("n", "<leader>st", function()
        M.open()
    end, { desc = "Settings TUI" })
end

return M
