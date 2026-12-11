-- Bespoke startpage / dashboard, modelled on the inkcell TUIs
-- (examples/inkcell-settings layouts + calendar chrome):
-- accent-bar header strip, hairline rule, animated ASCII art
-- (dashboard-art.aa frames, pre-extracted to dashboard_art.lua),
-- raised selection rows, inspector card, footer bar.
--
-- The previous startup pages (alpha-nvim, snacks dashboard) are
-- disconnected in their specs but their configuration is untouched;
-- revert by re-enabling them and removing this setup() call.
--
--   :Dashboard        (auto-opens on empty startup)

local M = {}

local ART = nil
do
    local ok, art = pcall(require, "mlamkadm.core.dashboard_art")
    if ok then
        ART = art
    end
end

local st = nil

-- ----------------------------------------------------------------------------
-- Helpers (display-width aware)
-- ----------------------------------------------------------------------------
local function dw(s)
    return vim.fn.strdisplaywidth(s)
end

local function pad_to(s, width)
    local d = dw(s)
    if d >= width then
        return s
    end
    return s .. string.rep(" ", width - d)
end

local function trunc_to(s, width)
    if dw(s) <= width then
        return s
    end
    local out, w = "", 0
    for _, ch in ipairs(vim.fn.split(s, "\\ze")) do
        local cw = dw(ch)
        if w + cw > width - 1 then
            break
        end
        out = out .. ch
        w = w + cw
    end
    return out .. "…"
end

local function center_pad(s, width)
    local d = dw(s)
    if d >= width then
        return trunc_to(s, width)
    end
    return string.rep(" ", math.floor((width - d) / 2)) .. s
end

local function byte_col(line, dcol)
    if dcol <= 0 then
        return 0
    end
    local w, b = 0, 0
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

local function define_hl()
    local links = {
        DashTitle = "Title",
        DashAccent = "Title",
        DashArt = "Title",
        DashDim = "Comment",
        DashKey = "Constant",
        DashVal = "String",
        DashStrip = "CursorLine",
    }
    for name, target in pairs(links) do
        pcall(vim.api.nvim_set_hl, 0, name, { link = target })
    end
    local cur = vim.api.nvim_get_hl(0, { name = "CursorLine", link = false })
    pcall(vim.api.nvim_set_hl, 0, "DashSel", { bg = cur.bg, fg = cur.fg, bold = true })
    pcall(vim.api.nvim_set_hl, 0, "DashStripBg", { bg = cur.bg })
end

-- ----------------------------------------------------------------------------
-- Menu items (parity with the previous snacks preset, plus settings)
-- ----------------------------------------------------------------------------
local function telescope_fn(name)
    return function()
        local ok, builtin = pcall(require, "telescope.builtin")
        if ok and builtin[name] then
            builtin[name]()
        else
            vim.notify("telescope unavailable", vim.log.levels.ERROR)
        end
    end
end

local ITEMS = {
    {
        key = "f",
        icon = "󰈞",
        label = "Find File",
        desc = "Telescope find_files",
        action = telescope_fn("find_files"),
    },
    {
        key = "r",
        icon = "",
        label = "Recent Files",
        desc = "Telescope oldfiles",
        action = telescope_fn("oldfiles"),
    },
    {
        key = "g",
        icon = "",
        label = "Live Grep",
        desc = "Telescope live_grep",
        action = telescope_fn("live_grep"),
    },
    {
        key = "s",
        icon = "󱍾",
        label = "Sessions",
        desc = "Browse auto-sessions",
        action = function()
            require("mlamkadm.core.session_manager").sessions_with_readme()
        end,
    },
    {
        key = "S",
        icon = "",
        label = "Restore Session",
        desc = "auto-session restore (cwd)",
        action = function()
            vim.cmd("SessionRestore")
        end,
    },
    {
        key = "n",
        icon = "󱌣",
        label = "New Session",
        desc = "Save named session",
        action = function()
            require("mlamkadm.core.session_manager").create_new_session()
        end,
    },
    {
        key = "w",
        icon = "",
        label = "Temp Workspace",
        desc = "Throwaway working session",
        action = function()
            require("mlamkadm.core.session_manager").create_temp_session()
        end,
    },
    {
        key = "D",
        icon = "",
        label = "Delete Session",
        desc = "Remove a saved session",
        action = function()
            require("mlamkadm.core.session_manager").delete_session()
        end,
    },
    {
        key = "t",
        icon = "",
        label = "TUI Commands",
        desc = "Terminal manager registry",
        action = function()
            require("mlamkadm.core.terminal").show_tui_registry()
        end,
    },
    {
        key = "b",
        icon = "",
        label = "btop",
        desc = "System monitor page",
        action = function()
            require("mlamkadm.core.ui").open_page("btop")
        end,
    },
    {
        key = ",",
        icon = "󱌣",
        label = "Settings",
        desc = "Settings TUI (<leader>st)",
        action = function()
            require("mlamkadm.core.settings").open()
        end,
    },
    {
        key = "q",
        icon = "",
        label = "Quit",
        desc = "Quit Neovim",
        action = function()
            vim.cmd("qa")
        end,
    },
}

-- ----------------------------------------------------------------------------
-- Inspector data
-- ----------------------------------------------------------------------------
local function git_branch()
    local out = vim.fn.system({ "git", "-C", vim.fn.getcwd(), "rev-parse", "--abbrev-ref", "HEAD" })
    if vim.v.shell_error ~= 0 then
        return ""
    end
    local b = vim.trim(out)
    if b == "" or b == "HEAD" then
        return ""
    end
    return b
end

local function short_fg(fg)
    if not fg or fg == "" then
        return ""
    end
    local toks = {}
    for tok in fg:gmatch("[^%s]+") do
        tok = tok:gsub("^'", ""):gsub("'$", ""):gsub('^"', ""):gsub('"$', "")
        if tok ~= "" then
            table.insert(toks, tok)
        end
    end
    if #toks == 0 then
        return ""
    end
    local prog = toks[1]:match("([^/]+)$") or toks[1]
    if #toks > 1 and toks[2]:sub(1, 1) ~= "-" then
        return prog .. " " .. toks[2]
    end
    return prog
end

local function snapshot()
    local snap = { branch = git_branch(), cwd = vim.fn.getcwd(), terminals = {}, recent = {} }
    local ok, D = pcall(require, "mlamkadm.core.termd")
    if ok then
        -- Only this project's sessions: nvim-<sha256(cwd)[:8]>-<ws>-<key>
        local prefix = "nvim-" .. vim.fn.sha256(snap.cwd):sub(1, 8) .. "-"
        local live = D.live_sessions()
        for name, s in pairs(live) do
            if name:sub(1, #prefix) == prefix then
                local rest = name:sub(#prefix + 1)
                local disp = rest:match("^[^%-]+%-(.+)$") or rest
                table.insert(snap.terminals, {
                    key = disp,
                    running = short_fg(s.fg),
                    size = s.alive and s.size or "dead",
                })
            end
        end
        table.sort(snap.terminals, function(a, b)
            return a.key < b.key
        end)
    end
    local home = vim.fn.expand("~")
    for i, f in ipairs(vim.v.oldfiles or {}) do
        if i > 5 then
            break
        end
        snap.recent[#snap.recent + 1] = f:sub(1, #home) == home and ("~" .. f:sub(#home + 1)) or f
    end
    return snap
end

-- ----------------------------------------------------------------------------
-- Render
-- ----------------------------------------------------------------------------
local function render()
    if not st or not vim.api.nvim_buf_is_valid(st.buf) then
        return
    end
    local cols = vim.o.columns
    local wide = cols >= 112
    local menu_w = wide and 46 or math.min(52, cols - 6)
    local art_w = ART and 56 or 0

    local lines = {}
    local hl = {}
    local function add(s)
        lines[#lines + 1] = s
        return #lines
    end
    local function span(row, c0, c1, group)
        hl[#hl + 1] = { row, c0, c1, group }
    end

    -- Header strip: accent bar + title left, project·branch·clock right.
    local clock = os.date("%H:%M")
    local proj = vim.fn.fnamemodify(vim.fn.getcwd(), ":t")
    local right_txt = proj
    if st.snap.branch ~= "" then
        right_txt = right_txt .. " · " .. st.snap.branch
    end
    right_txt = right_txt .. " · " .. clock
    local title_txt = " NEOVIM"
    local hrow = add("▌" .. pad_to(title_txt, math.max(1, cols - dw(right_txt) - 3)) .. " " .. right_txt)
    span(hrow, 0, -1, "DashStripBg")
    span(hrow, 0, 1, "DashAccent")
    span(hrow, 1, 1 + dw(title_txt), "DashTitle")
    span(hrow, cols - dw(right_txt) - 1, cols - 1, "DashDim")

    -- Hairline.
    local rule = add(string.rep("─", cols))
    span(rule, 0, -1, "DashDim")
    add("")

    -- Animated ASCII art (timer rewrites this range in place).
    st.art_top = #lines + 1
    st.art_pad = math.max(0, math.floor((cols - art_w) / 2))
    local frame = (ART and ART.frames[st.frame]) or { "✧ neovim" }
    for _, l in ipairs(frame) do
        local row = add(string.rep(" ", st.art_pad) .. l)
        span(row, st.art_pad, st.art_pad + dw(l), "DashArt")
    end
    add("")

    -- Body: menu (+ inspector when wide).
    local menu_first = #lines + 1
    local insp_lines = {}
    if wide then
        insp_lines[#insp_lines + 1] = "SESSION"
        insp_lines[#insp_lines + 1] = "cwd      " .. trunc_to(st.snap.cwd, 30)
        insp_lines[#insp_lines + 1] = "branch   " .. (st.snap.branch ~= "" and st.snap.branch or "—")
        insp_lines[#insp_lines + 1] = "terminals"
        if #st.snap.terminals == 0 then
            insp_lines[#insp_lines + 1] = "  (none via termd)"
        else
            for _, t in ipairs(st.snap.terminals) do
                local run = t.running ~= "" and t.running or "shell"
                insp_lines[#insp_lines + 1] = "  " .. trunc_to(t.key .. " · " .. run .. " · " .. t.size, 32)
            end
        end
        insp_lines[#insp_lines + 1] = ""
        insp_lines[#insp_lines + 1] = "RECENT"
        if #st.snap.recent == 0 then
            insp_lines[#insp_lines + 1] = "  (none)"
        else
            for _, f in ipairs(st.snap.recent) do
                insp_lines[#insp_lines + 1] = "  " .. trunc_to(f, 32)
            end
        end
    end

    local rows = math.max(#ITEMS, #insp_lines)
    for i = 1, rows do
        local item = ITEMS[i]
        local left = ""
        local row = #lines + 1
        if item then
            local sel = i == st.sel
            local accent = sel and "▌" or " "
            local icon = " " .. item.icon .. " "
            local key_txt = "[" .. item.key .. "]"
            local label_w = menu_w - 2 - dw(icon) - dw(key_txt) - 2
            left = string.format("%s%s%s %s", accent, icon, pad_to(item.label, math.max(8, label_w)), key_txt)
            left = trunc_to(left, menu_w)
            if sel then
                span(row, 0, dw(left), "DashSel")
                span(row, 0, 1, "DashAccent")
            end
            span(row, dw(left) - dw(key_txt), dw(left), "DashKey")
        end
        local line = pad_to(left, menu_w)
        if wide then
            local insp = insp_lines[i] or ""
            line = line .. " │ " .. insp
            if insp_lines[i] then
                span(row, menu_w + 3, menu_w + 3 + dw(insp), i == 1 and "DashTitle" or "DashVal")
            end
        end
        add(line)
    end
    st.menu_first = menu_first

    add("")
    -- Footer bar: accent + hints left, clock right.
    local hints = "j/k navigate · Enter run · single-key shortcuts · mouse wheel/click · q quit"
    local frow = add("▌ " .. pad_to(hints, math.max(1, cols - dw(clock) - 4)) .. " " .. clock)
    span(frow, 0, -1, "DashStripBg")
    span(frow, 0, 1, "DashAccent")
    span(frow, 1, 1 + dw(hints), "DashDim")

    vim.bo[st.buf].modifiable = true
    vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
    vim.bo[st.buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(st.buf, st.ns, 0, -1)
    for _, h in ipairs(hl) do
        local line = lines[h[1]] or ""
        local col0 = byte_col(line, math.min(h[2], dw(line)))
        local col1 = h[3] == -1 and #line or byte_col(line, math.min(h[3], dw(line)))
        if col1 > col0 then
            pcall(vim.api.nvim_buf_set_extmark, st.buf, st.ns, h[1] - 1, col0, {
                end_col = col1,
                hl_group = h[4],
                priority = 10,
            })
        end
    end
    pcall(vim.api.nvim_win_set_cursor, 0, { math.min(menu_first + st.sel - 1, #lines), 0 })
end

local function redraw_art()
    if not st or not ART then
        return
    end
    if vim.api.nvim_get_current_buf() ~= st.buf or not vim.api.nvim_buf_is_valid(st.buf) then
        return
    end
    st.frame = (st.frame % #ART.frames) + 1
    local frame = ART.frames[st.frame]
    local top = st.art_top
    if not top or top + #frame - 1 > vim.api.nvim_buf_line_count(st.buf) then
        return
    end
    local padded = {}
    for _, l in ipairs(frame) do
        padded[#padded + 1] = string.rep(" ", st.art_pad or 0) .. l
    end
    vim.bo[st.buf].modifiable = true
    pcall(vim.api.nvim_buf_set_lines, st.buf, top - 1, top - 1 + #frame, false, padded)
    vim.bo[st.buf].modifiable = false
end

local function stop_timer()
    if st and st.timer then
        st.timer:stop()
        st.timer:close()
        st.timer = nil
    end
end

local function activate()
    local item = ITEMS[st.sel]
    if item then
        stop_timer()
        item.action()
    end
end

local function move(dir)
    st.sel = ((st.sel - 1 + dir) % #ITEMS) + 1
    render()
end

function M.open()
    if st and vim.api.nvim_buf_is_valid(st.buf) then
        pcall(vim.api.nvim_win_set_buf, 0, st.buf)
        render()
        return
    end
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "mlamkadm-dashboard"
    vim.cmd("enew")
    vim.api.nvim_win_set_buf(0, buf)
    vim.wo[0].number = false
    vim.wo[0].relativenumber = false
    vim.wo[0].signcolumn = "no"
    vim.wo[0].wrap = false
    vim.wo[0].list = false
    vim.wo[0].cursorline = false

    st = {
        buf = buf,
        sel = 1,
        frame = 1,
        tick = 0,
        ns = vim.api.nvim_create_namespace("mlamkadm_dashboard"),
        snap = snapshot(),
    }
    render()

    local map = function(lhs, fn)
        vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true })
    end
    map("j", function()
        move(1)
    end)
    map("<Down>", function()
        move(1)
    end)
    map("k", function()
        move(-1)
    end)
    map("<Up>", function()
        move(-1)
    end)
    map("<CR>", activate)
    map("<Space>", activate)
    map("q", function()
        vim.cmd("qa")
    end)
    map("<Esc>", function()
        vim.cmd("qa")
    end)
    for _, item in ipairs(ITEMS) do
        local key = item.key
        if key ~= "j" and key ~= "k" and key ~= "q" then
            map(key, function()
                for i, it in ipairs(ITEMS) do
                    if it.key == key then
                        st.sel = i
                    end
                end
                activate()
            end)
        end
    end
    map("<MouseWheelDown>", function()
        move(2)
    end)
    map("<MouseWheelUp>", function()
        move(-2)
    end)
    map("<MouseLeft>", function()
        local m = vim.fn.getmousepos()
        if m.winid ~= vim.api.nvim_get_current_win() then
            return
        end
        local idx = m.row - (st.menu_first or 0) + 1
        if idx >= 1 and idx <= #ITEMS then
            if st.sel == idx then
                activate()
            else
                st.sel = idx
                render()
            end
        end
    end)

    vim.api.nvim_create_autocmd("BufWipeout", {
        buffer = buf,
        callback = function()
            stop_timer()
            st = nil
        end,
    })

    if ART then
        st.timer = (vim.uv or vim.loop).new_timer()
        st.timer:start(
            90,
            90,
            vim.schedule_wrap(function()
                if not st then
                    return
                end
                st.tick = st.tick + 1
                if st.tick % 22 == 0 then
                    st.snap = snapshot()
                    render()
                else
                    -- 33fps source at ~11 ticks/s: advance 3 frames/tick.
                    for _ = 1, 2 do
                        st.frame = (st.frame % #ART.frames) + 1
                    end
                    redraw_art()
                end
            end)
        )
    end
end

function M.setup()
    define_hl()
    vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("DashboardHighlights", { clear = true }),
        callback = define_hl,
        desc = "dashboard: re-link highlights after colorscheme change",
    })
    vim.api.nvim_create_user_command("Dashboard", function()
        M.open()
    end, { desc = "Open startpage/dashboard" })
    vim.api.nvim_create_autocmd("VimEnter", {
        group = vim.api.nvim_create_augroup("DashboardAutoOpen", { clear = true }),
        callback = function()
            if vim.fn.argc() > 0 then
                return
            end
            local buf = vim.api.nvim_get_current_buf()
            if vim.api.nvim_buf_get_name(buf) ~= "" then
                return
            end
            local lines = vim.api.nvim_buf_get_lines(buf, 0, 1, false)
            if #lines <= 1 and (lines[1] or "") == "" then
                vim.defer_fn(function()
                    -- Only if still on the empty startup buffer.
                    if vim.api.nvim_get_current_buf() == buf then
                        M.open()
                    end
                end, 50)
            end
        end,
        once = true,
    })
    vim.api.nvim_create_autocmd("VimResized", {
        group = vim.api.nvim_create_augroup("DashboardResize", { clear = true }),
        callback = function()
            if st then
                render()
            end
        end,
    })
end

return M
