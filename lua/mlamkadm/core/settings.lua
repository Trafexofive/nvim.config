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
        shell = "/bin/zsh", -- applies to newly spawned terminals
        close_key = "<C-t>", -- toggle/hide key (rebinds live)
        restore = true, -- restore sessions on editor start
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
        tabstop = 4,
        shiftwidth = 4, -- 0 = follow tabstop
        expandtab = true,
        autoindent = true,
        ignorecase = true,
        smartcase = true,
        incsearch = true,
        splitbelow = true,
        splitright = true,
        undofile = true,
        cursorcolumn = false,
        foldenable = true,
        foldmethod = "manual", -- manual | indent | marker
        mouse = "nvi", -- nvi | a | n | v | i | c | (empty = off)
        autosave = true, -- smart autosave on focus loss (options.lua)
    },
    appearance = {
        pumblend = 10,
        winblend = 10,
        background = "dark", -- dark | light
        winborder = "", -- global float border; "" = nvim default
        laststatus = 3,
        termguicolors = true,
    },
    lsp = {
        idle_min = 20,
        check_sec = 30,
        diag_virtual_text = false,
        diag_signs = true,
        diag_underline = true,
        diag_update_in_insert = false,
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

    local a = M.data.appearance
    vim.o.background = a.background
    vim.o.winborder = a.winborder
    vim.o.laststatus = a.laststatus
    vim.o.termguicolors = a.termguicolors

    vim.opt.tabstop = e.tabstop
    vim.opt.shiftwidth = e.shiftwidth
    vim.opt.expandtab = e.expandtab
    vim.opt.autoindent = e.autoindent
    vim.opt.ignorecase = e.ignorecase
    vim.opt.smartcase = e.smartcase
    vim.opt.incsearch = e.incsearch
    vim.opt.splitbelow = e.splitbelow
    vim.opt.splitright = e.splitright
    vim.opt.undofile = e.undofile
    vim.opt.cursorcolumn = e.cursorcolumn
    vim.opt.foldenable = e.foldenable
    vim.opt.foldmethod = e.foldmethod
    vim.o.mouse = e.mouse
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
    local d = M.data.lsp
    pcall(vim.diagnostic.config, {
        virtual_text = d.diag_virtual_text,
        signs = d.diag_signs,
        underline = d.diag_underline,
        update_in_insert = d.diag_update_in_insert,
    })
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
                {
                    key = "shell",
                    label = "Shell",
                    type = "enum",
                    values = { "/bin/zsh", "/bin/bash", "/usr/bin/fish" },
                    hint = "new terminals",
                },
                {
                    key = "close_key",
                    label = "Toggle key",
                    type = "keybind",
                    desc = "Key that toggles/hides the terminal popup. Activate, then press the combo to bind. Esc cancels.",
                },
                {
                    key = "restore",
                    label = "Restore on start",
                    type = "bool",
                    hint = "sessions restored on editor launch",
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
                { key = "tabstop", label = "Tab width", type = "number", min = 1, max = 8, step = 1 },
                {
                    key = "shiftwidth",
                    label = "Indent width",
                    type = "number",
                    min = 0,
                    max = 8,
                    step = 1,
                    hint = "0 = tab width",
                },
                { key = "expandtab", label = "Spaces for tabs", type = "bool" },
                { key = "autoindent", label = "Auto-indent", type = "bool" },
                { key = "ignorecase", label = "Case-insensitive search", type = "bool" },
                { key = "smartcase", label = "Case-sensitive subs", type = "bool" },
                { key = "incsearch", label = "Incremental search", type = "bool" },
                { key = "splitbelow", label = "Split below", type = "bool" },
                { key = "splitright", label = "Split right", type = "bool" },
                { key = "undofile", label = "Persistent undo", type = "bool" },
                { key = "cursorcolumn", label = "Cursor column", type = "bool" },
                { key = "foldenable", label = "Folding enabled", type = "bool" },
                { key = "foldmethod", label = "Fold method", type = "enum", values = { "manual", "indent", "marker" } },
                {
                    key = "mouse",
                    label = "Mouse mode",
                    type = "enum",
                    values = { "nvi", "a", "n", "v", "i", "c", "" },
                    fmt = function(v)
                        return v == "" and "(off)" or v
                    end,
                },
                { key = "autosave", label = "Smart autosave", type = "bool", hint = "on focus loss / mode change" },
            },
        },
        {
            cat = "Appearance",
            section = "appearance",
            items = {
                { key = "__theme", label = "Theme", type = "theme", theme = true },
                { key = "pumblend", label = "Popup transparency", type = "number", min = 0, max = 100, step = 5 },
                { key = "winblend", label = "Window transparency", type = "number", min = 0, max = 100, step = 5 },
                { key = "background", label = "Background", type = "enum", values = { "dark", "light" } },
                {
                    key = "winborder",
                    label = "Float border (global)",
                    type = "enum",
                    values = { "", "none", "single", "rounded", "double", "solid", "shadow" },
                    fmt = function(v)
                        return v == "" and "(nvim default)" or v
                    end,
                },
                {
                    key = "laststatus",
                    label = "Statusline",
                    type = "enum",
                    values = { 3, 2, 0 },
                    fmt = function(v)
                        return tostring(v) .. " (global/shared/off)"
                    end,
                },
                { key = "termguicolors", label = "True colors", type = "bool" },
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
                { key = "diag_virtual_text", label = "Diag: virtual text", type = "bool" },
                { key = "diag_signs", label = "Diag: signs", type = "bool" },
                { key = "diag_underline", label = "Diag: underline", type = "bool" },
                { key = "diag_update_in_insert", label = "Diag: live in insert", type = "bool" },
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

local function dw(str)
    return vim.fn.strdisplaywidth(str)
end

local function pad_to(str, width)
    local d = dw(str)
    if d >= width then
        return str
    end
    return str .. string.rep(" ", width - d)
end

-- Byte offset of display column dcol (0-based) in line: walk chars
-- accumulating display widths. (vim.fn.strbyteind does not exist;
-- vim.str_byteindex converts char index, not display columns.)
local function byte_for_display_col(line, dcol)
    if dcol <= 0 then
        return 0
    end
    local w = 0
    local b = 0
    for _, ch in ipairs(vim.fn.split(line, "\\ze")) do
        local cw = dw(ch)
        if w + cw > dcol then
            break
        end
        w = w + cw
        b = b + #ch
    end
    return b
end

local function truncate_to(str, width)
    if dw(str) <= width then
        return str
    end
    local out = ""
    local w = 0
    for _, ch in ipairs(vim.fn.split(str, "\\ze")) do
        local cw = dw(ch)
        if w + cw > width - 1 then
            break
        end
        out = out .. ch
        w = w + cw
    end
    return out .. "…"
end

-- Themed highlight groups: links follow the active colorscheme, so the
-- page re-skins itself on every theme switch. Selected row gets the
-- CursorLine background + bold (a plain link would lose the bold).
local function define_hl()
    local links = {
        SettingsTitle = "Title",
        SettingsPath = "Comment",
        SettingsBorder = "FloatBorder",
        SettingsCatSel = "PmenuSel",
        SettingsValBool = "String",
        SettingsValEnum = "Function",
        SettingsValNum = "Constant",
        SettingsValPct = "Number",
        SettingsValOff = "Comment",
        SettingsModified = "WarningMsg",
    }
    for name, target in pairs(links) do
        pcall(vim.api.nvim_set_hl, 0, name, { link = target })
    end
    local cur = vim.api.nvim_get_hl(0, { name = "CursorLine", link = false })
    pcall(vim.api.nvim_set_hl, 0, "SettingsItemSel", { bg = cur.bg, fg = cur.fg, bold = true })
end

local function value_group(item, val)
    if item.type == "bool" then
        return val == "on" and "SettingsValBool" or "SettingsValOff"
    elseif item.type == "percent" then
        return "SettingsValPct"
    elseif item.type == "number" then
        return "SettingsValNum"
    end
    return "SettingsValEnum"
end

-- Items visible under the current search filter (all categories share
-- the same shape: st.item_idx indexes into this filtered list).
local function vis_items(st)
    local cat = st.cats[st.cat_idx]
    local q = (st.filter or ""):lower()
    local out = {}
    for _, it in ipairs(cat.items) do
        local hay = (it.label .. " " .. it.key .. " " .. (it.hint or "") .. " " .. (it.desc or "")):lower()
        if q == "" or hay:find(q, 1, true) then
            out[#out + 1] = it
        end
    end
    return out
end

local function slider_str(item, val, val_str, width)
    local mn, mx, cur
    if item.type == "percent" then
        mn, mx, cur = 0, 1, val
    else
        mn, mx, cur = item.min or 0, item.max or 100, val
    end
    local bar_w = math.min(12, math.max(6, math.floor((width or 20) / 3)))
    local span = mx - mn
    local frac = span > 0 and math.max(0, math.min(1, (cur - mn) / span)) or 0
    local pos = math.floor(frac * (bar_w - 1) + 0.5)
    local chars = {}
    for i = 0, bar_w - 1 do
        if i == pos then
            chars[#chars + 1] = "●"
        elseif i < pos then
            chars[#chars + 1] = "━"
        else
            chars[#chars + 1] = "─"
        end
    end
    return table.concat(chars) .. " " .. val_str
end

-- Render one control's value the way inkcell-settings does: segmented
-- chips for small enums, chevrons for larger ones, sliders for ranged
-- numbers, pills for bools, keycap brackets for keybinds.
local function control_str(item, section, selected, width)
    local val = item_value(item, section)
    local vs = format_value(item, section)
    if item.type == "bool" then
        return val and "● on" or "○ off"
    elseif item.type == "keybind" then
        return "[ " .. tostring(val) .. " ]"
    elseif item.type == "percent" or item.type == "number" then
        return slider_str(item, val, vs, width or 24)
    elseif item.type == "enum" or item.type == "theme" then
        local opts = item.theme and theme_values() or item.values
        if opts and #opts <= 4 then
            local chips = {}
            local total = 0
            for _, o in ipairs(opts) do
                local disp = o == val and ("[ " .. format_value(item, section) .. " ]") or tostring(o)
                if o ~= val then
                    disp = " " .. tostring(o) .. " "
                end
                chips[#chips + 1] = disp
                total = total + dw(disp) + 1
            end
            if not width or total <= width then
                return table.concat(chips, " ")
            end
        end
        if selected then
            return "‹ " .. vs .. " ›"
        end
        return vs
    end
    return vs
end

-- Tiny geometry mock for the terminal.style preview.
local function style_mock(style, w)
    local top = "╭" .. string.rep("─", math.max(2, w - 2)) .. "╮"
    local bot = "╰" .. string.rep("─", math.max(2, w - 2)) .. "╯"
    local mid = "│" .. string.rep(" ", math.max(0, w - 2)) .. "│"
    if style == "fullscreen" then
        return { top, mid, mid, mid, bot }
    elseif style == "bottom" then
        local bar = string.rep("─", w)
        return { "", "", bar, mid, bot }
    elseif style == "right" then
        local seg = "│" .. string.rep(" ", 6)
        return { seg, seg, seg, seg, seg }
    elseif style == "left" then
        local seg = string.rep(" ", 6) .. "│"
        return { seg, seg, seg, seg, seg }
    end
    local bw = math.max(8, math.floor(w * 0.55))
    local btop = "╭" .. string.rep("─", bw - 2) .. "╮"
    local bmid = "│ terminal" .. string.rep(" ", math.max(0, bw - 11)) .. "│"
    local bbot = "╰" .. string.rep("─", bw - 2) .. "╯"
    local pad = string.rep(" ", math.max(0, math.floor((w - bw) / 2)))
    return { "", pad .. btop, pad .. bmid, pad .. bbot, "" }
end

local function wrap_text(s, width)
    local out = {}
    local line = ""
    for word in s:gmatch("%S+") do
        local cand = line == "" and word or (line .. " " .. word)
        if dw(cand) > width and line ~= "" then
            out[#out + 1] = line
            line = word
        else
            line = cand
        end
    end
    if line ~= "" then
        out[#out + 1] = line
    end
    return out
end

local function default_str(item, section)
    local dv = item_default(item, section)
    if item.type == "bool" then
        return dv and "on" or "off"
    elseif item.type == "percent" then
        return string.format("%d%%", math.floor(dv * 100 + 0.5))
    end
    return tostring(dv)
end

-- Inspector card lines (wide layout): label, key, preview, desc,
-- default, status, notice. Mirrors inkcell draw_inspector_card.
local function inspector_lines(st, item, cat, width)
    local L = {}
    local function add(s)
        L[#L + 1] = truncate_to(s, width)
    end
    add(item.label)
    add(cat.section .. "." .. (item.theme and "theme" or item.key))
    add("")
    add("PREVIEW")
    if cat.section == "terminal" and item.key == "style" then
        for _, l in ipairs(style_mock(M.get("terminal.style"), width)) do
            add(l)
        end
    else
        add(control_str(item, cat.section, true, width))
        add("")
    end
    add("")
    local desc = item.desc or item.hint or ""
    if desc ~= "" then
        for _, l in ipairs(wrap_text(desc, width)) do
            add(l)
        end
        add("")
    end
    add("default: " .. default_str(item, cat.section))
    add(is_modified(item, cat.section) and "● modified from default" or "default")
    if st.notice and st.notice ~= "" then
        add("")
        add(st.notice)
    end
    return L
end

local function render(st)
    local cats = st.cats
    local cat = cats[st.cat_idx]
    local items = vis_items(st)
    local win_w = vim.api.nvim_win_get_width(st.win)
    local win_h = vim.api.nvim_win_get_height(st.win)
    local inner_w = math.max(20, win_w - 2)
    local rail_mode = inner_w >= 78
    local rail_w = rail_mode and 16 or 0

    local top_pad = rail_mode and 2 or 4
    local page = math.max(1, win_h - 2 - top_pad - 3)
    st.page = page
    st.item_idx = math.max(1, math.min(st.item_idx, #items))
    if st.item_idx < st.scroll then
        st.scroll = st.item_idx
    elseif st.item_idx > st.scroll + page - 1 then
        st.scroll = st.item_idx - page + 1
    end
    st.scroll = math.max(1, math.min(st.scroll, math.max(1, #items - page + 1)))

    local label_w = 0
    for _, it in ipairs(items) do
        label_w = math.max(label_w, dw(it.label))
    end
    local pane_w = inner_w - rail_w - (rail_mode and 3 or 0) - 2
    local insp_mode = rail_mode and inner_w >= 118
    if insp_mode then
        pane_w = pane_w - 33
    end
    label_w = math.min(label_w, math.max(12, pane_w - 24))

    local lines = {}
    local hl = {}
    local function add_line(s)
        lines[#lines + 1] = s
        return #lines
    end

    local path_txt = STATE_FILE
    local title_txt = "  Settings"
    local avail = inner_w - dw(title_txt) - 3
    if dw(path_txt) > avail then
        local keep = math.max(4, avail - 1)
        path_txt = "…" .. path_txt:sub(-keep)
    end
    if st.searching then
        path_txt = "/" .. (st.filter or "") .. "_"
    end
    local head = pad_to(title_txt, inner_w - dw(path_txt) - 1) .. " " .. path_txt
    local hrow = add_line(head)
    hl[#hl + 1] = { hrow, 0, dw(title_txt), "SettingsTitle" }
    hl[#hl + 1] = { hrow, dw(head) - dw(path_txt), dw(head), "SettingsPath" }
    add_line("")

    local item_first_row
    if rail_mode then
        local vis_last = math.min(#items, st.scroll + page - 1)
        local insp = nil
        if insp_mode and items[st.item_idx] then
            insp = inspector_lines(st, items[st.item_idx], cat, 30)
        end
        local rows = math.max(#cats, vis_last - st.scroll + 1, insp and #insp or 0)
        item_first_row = #lines + 1
        for i = 1, rows do
            local left = ""
            if cats[i] then
                local mark = (st.focus == "cat" and i == st.cat_idx) and "▸ " or "  "
                left = mark .. cats[i].cat
                if st.focus == "cat" and i == st.cat_idx then
                    hl[#hl + 1] = { #lines + 1, 1, 1 + dw(mark) + dw(cats[i].cat), "SettingsCatSel" }
                end
            end
            local item_str = ""
            local idx = st.scroll + i - 1
            local item = items[idx]
            if item then
                local mark = (st.focus == "items" and idx == st.item_idx) and "▸ " or "  "
                local dot = is_modified(item, cat.section) and " ●" or ""
                local val_w = math.max(10, pane_w - label_w - 4 - (dot ~= "" and 2 or 0))
                local val = control_str(item, cat.section, idx == st.item_idx, val_w)
                item_str = string.format("%s%s %s%s", mark, pad_to(item.label, label_w), pad_to(val, val_w), dot)
                item_str = truncate_to(item_str, pane_w)
                if idx == st.item_idx and st.focus == "items" then
                    hl[#hl + 1] = { #lines + 1, 1 + rail_w + 3, 1 + rail_w + 3 + dw(item_str), "SettingsItemSel" }
                end
                local vg = value_group(item, val)
                local vstart = 1 + rail_w + 3 + 2 + label_w + 1
                hl[#hl + 1] = { #lines + 1, vstart, vstart + dw(val), vg }
                if dot ~= "" then
                    hl[#hl + 1] = { #lines + 1, vstart + val_w, vstart + val_w + 2, "SettingsModified" }
                end
            end
            if not item and i == 1 and #items == 0 then
                item_str = "  no matching settings"
            end
            local full_line = string.format(" %s │ %s", pad_to(left, rail_w), pad_to(item_str, pane_w))
            if insp_mode then
                local il = (insp and insp[i]) or ""
                full_line = full_line .. " │ " .. il
                hl[#hl + 1] = {
                    #lines + 1,
                    1 + rail_w + 3 + pane_w + 3,
                    1 + rail_w + 3 + pane_w + 3 + dw(il),
                    i == 1 and "SettingsTitle" or "Comment",
                }
            end
            add_line(full_line)
        end
        if st.scroll > 1 and lines[item_first_row] then
            lines[item_first_row] = lines[item_first_row]:gsub("│", "▲", 1)
        end
        if vis_last < #items and lines[item_first_row + rows - 1] then
            local r = item_first_row + rows - 1
            lines[r] = lines[r]:gsub("│", "▼", 1)
        end
    else
        local tabs = {}
        local tab_spans = {}
        local acc = 1
        for i, c in ipairs(cats) do
            local t = (i == st.cat_idx) and ("[ " .. c.cat .. " ]") or ("  " .. c.cat .. "  ")
            table.insert(tabs, t)
            table.insert(tab_spans, { acc, acc + dw(t), i == st.cat_idx })
            acc = acc + dw(t) + 1
        end
        local tabrow = add_line(" " .. pad_to(table.concat(tabs, " "), inner_w - 1))
        for _, sp in ipairs(tab_spans) do
            if sp[3] then
                hl[#hl + 1] = { tabrow, sp[1], sp[2], "SettingsCatSel" }
            end
        end
        add_line("")
        item_first_row = #lines + 1
        local vis_last = math.min(#items, st.scroll + page - 1)
        for idx = st.scroll, vis_last do
            local item = items[idx]
            local mark = (st.focus == "items" and idx == st.item_idx) and "▸ " or "  "
            local dot = is_modified(item, cat.section) and " ●" or ""
            local val_w = math.max(10, pane_w - label_w - 4 - (dot ~= "" and 2 or 0))
            local val = control_str(item, cat.section, idx == st.item_idx, val_w)
            local s = string.format("%s%s %s%s", mark, pad_to(item.label, label_w), pad_to(val, val_w), dot)
            s = truncate_to(s, pane_w)
            local row = add_line(" " .. s)
            if idx == st.item_idx and st.focus == "items" then
                hl[#hl + 1] = { row, 1, 1 + dw(s), "SettingsItemSel" }
            end
            local vg = value_group(item, val)
            local vstart = 1 + 2 + label_w + 1
            hl[#hl + 1] = { row, vstart, vstart + dw(val), vg }
            if dot ~= "" then
                hl[#hl + 1] = { row, vstart + val_w, vstart + val_w + 2, "SettingsModified" }
            end
        end
        if st.scroll > 1 and lines[item_first_row] then
            lines[item_first_row] = "▲ " .. lines[item_first_row]:sub(3)
        end
        if vis_last < #items and lines[#lines] then
            lines[#lines] = "▼ " .. lines[#lines]:sub(3)
        end
    end
    st._item_first_row = item_first_row
    st._rail_mode = rail_mode
    st._rail_w = rail_w

    add_line("")
    local sel_item = items[st.item_idx]
    local detail = ""
    if sel_item then
        detail = cat.cat .. " · " .. sel_item.label .. " = " .. format_value(sel_item, cat.section)
        if sel_item.hint then
            detail = detail .. "  (" .. sel_item.hint .. ")"
        end
        if is_modified(sel_item, cat.section) then
            detail = detail .. "  ● modified (r resets)"
        end
    end
    local drow = add_line("  " .. truncate_to(detail, inner_w - 2))
    hl[#hl + 1] = { drow, 0, -1, "Comment" }
    local help = st.focus == "cat" and "Tab/l/right items · j/k category · q/Esc close · changes save instantly"
        or "j/k move · h/l/Enter change · e type · r reset · Tab categories · q/Esc close"
    local hrow2 = add_line("  " .. truncate_to(help, inner_w - 2))
    hl[#hl + 1] = { hrow2, 0, -1, "Comment" }

    vim.bo[st.buf].modifiable = true
    vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
    vim.bo[st.buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(st.buf, st.ns, 0, -1)
    for _, h in ipairs(hl) do
        local line = lines[h[1]] or ""
        local col0 = byte_for_display_col(line, math.min(h[2], dw(line)))
        local col1
        if h[3] == -1 then
            col1 = #line
        else
            col1 = byte_for_display_col(line, math.min(h[3], dw(line)))
        end
        if col1 > col0 then
            pcall(vim.api.nvim_buf_set_extmark, st.buf, st.ns, h[1] - 1, col0, {
                end_col = col1,
                hl_group = h[4],
                priority = 10,
            })
        end
    end

    local crow
    if st.focus == "cat" then
        crow = rail_mode and (st.cat_idx + 2) or 3
    else
        crow = item_first_row + (st.item_idx - st.scroll)
    end
    crow = math.max(1, math.min(crow, #lines))
    pcall(vim.api.nvim_win_set_cursor, st.win, { crow, 0 })
end

local function normalize_key(k)
    if k == "\27" then
        return nil
    end
    local seq = {
        ["\27[A"] = "<Up>",
        ["\27[B"] = "<Down>",
        ["\27[C"] = "<Right>",
        ["\27[D"] = "<Left>",
        ["\27[H"] = "<Home>",
        ["\27[F"] = "<End>",
        ["\27[Z"] = "<S-Tab>",
        ["\27OP"] = "<F1>",
        ["\27OQ"] = "<F2>",
        ["\27OR"] = "<F3>",
        ["\27OS"] = "<F4>",
        ["\27[11~"] = "<F1>",
        ["\27[12~"] = "<F2>",
        ["\27[13~"] = "<F3>",
        ["\27[14~"] = "<F4>",
        ["\27[15~"] = "<F5>",
        ["\27[17~"] = "<F6>",
        ["\27[18~"] = "<F7>",
        ["\27[19~"] = "<F8>",
        ["\27[20~"] = "<F9>",
        ["\27[21~"] = "<F10>",
        ["\27[23~"] = "<F11>",
        ["\27[24~"] = "<F12>",
        ["\27[3~"] = "<Del>",
        ["\27[5~"] = "<PageUp>",
        ["\27[6~"] = "<PageDown>",
    }
    if seq[k] then
        return seq[k]
    end
    if #k == 1 then
        local b = k:byte()
        if b == 13 then
            return "<CR>"
        elseif b == 9 then
            return "<Tab>"
        elseif b == 32 then
            return "<Space>"
        elseif b < 32 then
            return "<C-" .. string.char(b + 64) .. ">"
        end
        return k
    end
    return nil
end

local function capture_keybind(st, item, path)
    st.notice = "press a key for " .. item.label .. " (Esc cancels)"
    render(st)
    local done = false
    vim.on_key(function(k)
        if done then
            return
        end
        done = true
        vim.on_key(nil, st.cap_ns)
        local norm = normalize_key(k)
        if norm then
            M.set(path, norm)
            st.notice = "bound " .. item.label .. " -> " .. norm
        else
            st.notice = "keybind unchanged"
        end
        if ui_state == st then
            render(st)
        end
    end, st.cap_ns)
end

local function adjust(st, dir)
    local cat = st.cats[st.cat_idx]
    local item = vis_items(st)[st.item_idx]
    if item and item.type == "keybind" then
        capture_keybind(st, item, cat.section .. "." .. item.key)
        return
    end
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

--- Enter/Space/click-again activation: enum picker for large option
--- lists, keybind capture for keybind fields, cycle otherwise.
local function activate(st)
    local cat = st.cats[st.cat_idx]
    local item = vis_items(st)[st.item_idx]
    if not item then
        return
    end
    local path = cat.section .. "." .. item.key
    if item.type == "keybind" then
        capture_keybind(st, item, path)
        return
    end
    local values = item.theme and theme_values() or item.values
    if (item.type == "enum" or item.theme) and values and #values > 4 then
        local cur = item_value(item, cat.section)
        vim.ui.select(values, {
            prompt = item.label,
            format_item = function(v)
                return (v == cur and "▸ " or "  ") .. tostring(v)
            end,
        }, function(choice)
            if choice then
                if item.theme then
                    local ok, theme = pcall(require, "mlamkadm.core.theme")
                    if ok then
                        theme.apply_theme(choice)
                    end
                else
                    M.set(path, choice)
                end
                st.notice = "saved " .. item.label .. " = " .. tostring(choice)
                if ui_state == st then
                    render(st)
                end
            end
        end)
        return
    end
    adjust(st, 1)
end

local function edit_value(st)
    local cat = st.cats[st.cat_idx]
    local item = vis_items(st)[st.item_idx]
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
        if item.type == "keybind" then
            local t = vim.trim(input)
            nv = t ~= "" and t or nil
        elseif item.type == "bool" then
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

-- While searching, printable buffer maps (r/e/q/j/k...) must not fire:
-- vim.on_key returning "" does not reliably suppress them, so suspend
-- the conflicting buffer-local maps for the duration of the search.
local SEARCH_CONFLICTS = {
    "r",
    "e",
    "q",
    "h",
    "l",
    "j",
    "k",
    "<Tab>",
    "<S-Tab>",
    "<CR>",
    " ",
    "<Right>",
    "<Left>",
    "<Up>",
    "<Down>",
    "<MouseWheelDown>",
    "<MouseWheelUp>",
    "<MouseLeft>",
}

local function suspend_maps(st)
    st._saved_maps = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(st.buf, "n")) do
        for _, lhs in ipairs(SEARCH_CONFLICTS) do
            if m.lhs == lhs then
                st._saved_maps[lhs] = m
                pcall(vim.api.nvim_buf_del_keymap, st.buf, "n", lhs)
            end
        end
    end
end

local function resume_maps(st)
    if not st._saved_maps then
        return
    end
    for lhs, m in pairs(st._saved_maps) do
        local opts = { buffer = st.buf, silent = true }
        if m.desc and m.desc ~= "" then
            opts.desc = m.desc
        end
        if m.callback then
            vim.keymap.set("n", lhs, m.callback, opts)
        elseif m.rhs then
            vim.keymap.set("n", lhs, m.rhs, opts)
        end
    end
    st._saved_maps = nil
end

local function close_ui()
    if ui_state then
        if ui_state.search_ns then
            vim.on_key(nil, ui_state.search_ns)
        end
        if ui_state.cap_ns then
            vim.on_key(nil, ui_state.cap_ns)
        end
    end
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
        scroll = 1,
        filter = "",
        searching = false,
        notice = "",
        ns = vim.api.nvim_create_namespace("mlamkadm_settings"),
    }
    local width = math.min(150, vim.o.columns - 4)
    local max_items = 0
    for _, c in ipairs(st.cats) do
        max_items = math.max(max_items, #c.items)
    end
    local rows = math.max(#st.cats, max_items) + 8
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

    st.search_ns = vim.api.nvim_create_namespace("mlamkadm_settings_search")
    st.cap_ns = vim.api.nvim_create_namespace("mlamkadm_settings_capture")
    vim.on_key(function(k)
        if not ui_state or ui_state ~= st or not st.searching then
            return
        end
        if k == "\27" or k == "\r" or k == "\n" then
            st.searching = false
            -- Defer: restoring now would let this same CR/Esc press fire
            -- the just-restored buffer map (activate/close) immediately.
            vim.schedule(function()
                resume_maps(st)
            end)
        elseif k == "\127" or k == "\8" then
            st.filter = (st.filter or ""):sub(1, -2)
            st.item_idx = 1
            st.scroll = 1
        elseif k == "\27[A" then
            st.item_idx = math.max(1, st.item_idx - 1)
        elseif k == "\27[B" then
            st.item_idx = math.min(math.max(1, #vis_items(st)), st.item_idx + 1)
        elseif #k == 1 and k:byte() >= 32 then
            st.filter = (st.filter or "") .. k
            st.item_idx = 1
            st.scroll = 1
        end
        render(st)
        return ""
    end, st.search_ns)

    local function map(lhs, fn)
        vim.keymap.set("n", lhs, fn, { buffer = st.buf, nowait = true, silent = true })
    end
    local function clamp_items()
        st.item_idx = math.max(1, math.min(st.item_idx, #st.cats[st.cat_idx].items))
    end
    map("<MouseLeft>", function()
        local m = vim.fn.getmousepos()
        if m.winid ~= st.win then
            return
        end
        local row = m.row
        if st._rail_mode and m.column <= (st._rail_w or 0) + 2 then
            local ci = row - 2
            if ci >= 1 and st.cats[ci] then
                st.cat_idx = ci
                st.item_idx = 1
                st.scroll = 1
                st.focus = "cat"
                render(st)
            end
            return
        end
        if st._item_first_row and row >= st._item_first_row then
            local cat = st.cats[st.cat_idx]
            local idx = st.scroll + (row - st._item_first_row)
            if idx >= 1 and idx <= #vis_items(st) then
                if st.focus == "items" and st.item_idx == idx then
                    activate(st)
                else
                    st.item_idx = idx
                    st.focus = "items"
                end
                render(st)
            end
        end
    end)
    map("<MouseWheelDown>", function()
        st.focus = "items"
        st.item_idx = math.min(math.max(1, #vis_items(st)), st.item_idx + 2)
        render(st)
    end)
    map("<MouseWheelUp>", function()
        st.focus = "items"
        st.item_idx = math.max(1, st.item_idx - 2)
        render(st)
    end)
    local function start_search()
        suspend_maps(st)
        st.searching = true
        st.focus = "items"
        render(st)
    end
    map("/", start_search)
    map("<C-f>", start_search)
    map("q", close_ui)
    map("<Esc>", function()
        if st.filter ~= nil and st.filter ~= "" then
            st.filter = ""
            st.item_idx = 1
            st.scroll = 1
            render(st)
        else
            close_ui()
        end
    end)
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
            activate(st)
        end
        render(st)
    end)
    map("<Space>", function()
        if st.focus == "items" then
            activate(st)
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
        local item = vis_items(st)[st.item_idx]
        if not item then
            return
        end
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
    define_hl()
    vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("SettingsHighlights", { clear = true }),
        callback = define_hl,
        desc = "settings: re-link TUI highlights after colorscheme change",
    })
    M.apply_editor()
    vim.api.nvim_create_user_command("Settings", function()
        M.open()
    end, { desc = "Open settings TUI" })
    vim.keymap.set("n", "<leader>st", function()
        M.open()
    end, { desc = "Settings TUI" })
end

return M
