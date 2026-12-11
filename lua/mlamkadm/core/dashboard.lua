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
-- Art data (568K of segment tables) loads lazily on first open:
-- parsing it at startup cost ~52ms on every launch.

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
        DashOk = "String",
        DashArt1 = "Title",
        DashArt2 = "String",
        DashArt3 = "Function",
        DashArt4 = "Constant",
    }
    for name, target in pairs(links) do
        pcall(vim.api.nvim_set_hl, 0, name, { link = target })
    end
    local cur = vim.api.nvim_get_hl(0, { name = "CursorLine", link = false })
    pcall(vim.api.nvim_set_hl, 0, "DashSel", { bg = cur.bg, fg = cur.fg, bold = true })
    pcall(vim.api.nvim_set_hl, 0, "DashStripBg", { bg = cur.bg })
    local pmenu = vim.api.nvim_get_hl(0, { name = "Pmenu", link = false })
    if pmenu.bg then
        pcall(vim.api.nvim_set_hl, 0, "DashPanel", { bg = pmenu.bg })
    end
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
        key = "k",
        icon = "󰌌",
        label = "Keybinds",
        desc = "Search all keybindings",
        action = function()
            require("mlamkadm.core.keybinds_menu").open()
        end,
    },
    {
        key = "T",
        icon = "",
        label = "Terminal",
        desc = "Toggle last-active terminal",
        action = function()
            require("mlamkadm.core.terminal").toggle_last_active()
        end,
    },
    {
        key = "d",
        icon = "",
        label = "Deepsearch",
        desc = "Cortex deepsearch agent",
        action = function()
            require("mlamkadm.core.cortex").open_agent("deepsearch")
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

local function terminals_from(live, cwd)
    local out = {}
    if not live then
        return out
    end
    -- Only this project's sessions: nvim-<sha256(cwd)[:8]>-<ws>-<key>
    local prefix = "nvim-" .. vim.fn.sha256(cwd):sub(1, 8) .. "-"
    for name, s in pairs(live) do
        if name:sub(1, #prefix) == prefix then
            local rest = name:sub(#prefix + 1)
            local disp = rest:match("^[^%-]+%-(.+)$") or rest
            table.insert(out, {
                key = disp,
                running = short_fg(s.fg),
                size = s.alive and s.size or "dead",
            })
        end
    end
    table.sort(out, function(a, b)
        return a.key < b.key
    end)
    return out
end

local function empty_snap()
    local snap = {
        branch = "",
        cwd = vim.fn.getcwd(),
        terminals = {},
        recent = {},
        sessions = {},
        loadavg = "—",
        dirty = -1,
    }
    -- Cheap local fills only (filesystem reads, no forks): the
    -- dashboard opens and renders immediately, data streams in async.
    local sess_dir = vim.fn.stdpath("data") .. "/sessions"
    local files = vim.fn.glob(sess_dir .. "/*.vim", false, true)
    table.sort(files, function(a, b)
        return vim.fn.getftime(a) > vim.fn.getftime(b)
    end)
    for i, f in ipairs(files) do
        if i > 8 then
            break
        end
        snap.sessions[#snap.sessions + 1] = vim.fn.fnamemodify(f, ":t"):gsub("%.vim$", ""):gsub("%%", "/")
    end
    local la = io.open("/proc/loadavg", "r")
    if la then
        snap.loadavg = la:read("*l"):match("^(%S+)") or "—"
        la:close()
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

-- Async data fill: termd list + one git status fork, both off the
-- render path. cb fires (scheduled) once both land.
local function refresh_async(snap, cb)
    local done = 0
    local fired = false
    local function fin()
        done = done + 1
        if done >= 2 and not fired then
            fired = true
            if cb then
                vim.schedule(cb)
            end
        end
    end
    local ok, D = pcall(require, "mlamkadm.core.termd")
    if ok then
        D.live_sessions_async(function(map)
            snap.terminals = terminals_from(map, snap.cwd)
            fin()
        end)
    else
        fin()
    end
    local ok2 = pcall(
        vim.system,
        { "git", "-C", snap.cwd, "status", "--porcelain=v1", "-b" },
        { text = true },
        function(res)
            local dirty = -1
            if res and res.code == 0 and res.stdout then
                dirty = 0
                for line in res.stdout:gmatch("[^\n]+") do
                    if line:sub(1, 2) == "##" then
                        snap.branch = line:match("## ([^ .]+)") or ""
                    else
                        dirty = dirty + 1
                    end
                end
            end
            snap.dirty = dirty
            fin()
        end
    )
    if not ok2 then
        fin()
    end
end

local ART_CENTER = nil
local SRC_HL = {}
-- Highlight group per source-art truecolor, created lazily. The art
-- carries its own palette (16k distinct fg values in the source);
-- theme-linked bands were the "following gruvbox" bug.
local function src_hl(fghex)
    local g = SRC_HL[fghex]
    if g then
        return g
    end
    g = "DashSrc" .. fghex
    SRC_HL[fghex] = g
    pcall(vim.api.nvim_set_hl, 0, g, { fg = tonumber(fghex, 16) })
    return g
end

local ART_ROW_BOUNDS = nil
-- First/last rows containing ink across all frames. Row selection
-- spans this band evenly: full art, never cropped, no empty rows.
local function art_row_bounds()
    if ART_ROW_BOUNDS then
        return ART_ROW_BOUNDS[1], ART_ROW_BOUNDS[2]
    end
    local mn, mx = nil, 0
    if ART then
        for _, frame in ipairs(ART.frames) do
            for ri, segs in ipairs(frame) do
                for _, sg in ipairs(segs) do
                    if sg[2]:find("[^%s]") then
                        if not mn or ri < mn then
                            mn = ri
                        end
                        if ri > mx then
                            mx = ri
                        end
                        break
                    end
                end
            end
        end
    end
    ART_ROW_BOUNDS = { mn or 1, mx > 0 and mx or 1 }
    return ART_ROW_BOUNDS[1], ART_ROW_BOUNDS[2]
end

-- Squash the ink band into out_h rows by overlay-merging slabs of
-- source rows (bottom-most ink wins per cell): full height kept,
-- density kept, never a cropped slice or sparse sampling.
local function art_display_rows(frame, out_h)
    local rmin, rmax = art_row_bounds()
    local band = rmax - rmin + 1
    local rows = {}
    for o = 0, out_h - 1 do
        local lo = rmin + math.floor(o * band / out_h)
        local hi = rmin + math.floor((o + 1) * band / out_h) - 1
        local cells = {}
        local maxc = -1
        for ri = lo, hi do
            local col = 0
            for _, sg in ipairs(frame[ri] or {}) do
                for _, ch in ipairs(vim.fn.split(sg[2], "\\ze")) do
                    if ch ~= " " then
                        cells[col] = { ch, sg[1] }
                        if col > maxc then
                            maxc = col
                        end
                    end
                    col = col + 1
                end
            end
        end
        local segs = {}
        local col = 0
        while col <= maxc do
            local cell = cells[col]
            local fg = cell and cell[2] or "000000"
            local buf = cell and cell[1] or " "
            col = col + 1
            while col <= maxc do
                local c2 = cells[col]
                local fg2 = c2 and c2[2] or "000000"
                if fg2 ~= fg then
                    break
                end
                buf = buf .. (c2 and c2[1] or " ")
                col = col + 1
            end
            segs[#segs + 1] = { fg, buf }
        end
        rows[#rows + 1] = segs
    end
    return rows
end

local function art_line_text(segs)
    local parts = {}
    for _, sg in ipairs(segs) do
        parts[#parts + 1] = sg[2]
    end
    return table.concat(parts)
end

-- Average ink centre across all frames: centering by this keeps the
-- animation's visual mass centred without per-frame jitter.
local function art_center()
    if ART_CENTER then
        return ART_CENTER
    end
    local sum, n = 0, 0
    if ART then
        for _, frame in ipairs(ART.frames) do
            local first, last = nil, 0
            for _, segs in ipairs(frame) do
                local pos = 0
                for _, sg in ipairs(segs) do
                    local t = sg[2]
                    local lead = t:find("[^%s]")
                    if lead then
                        local fw = dw(t:sub(1, lead - 1))
                        if not first or pos + fw < first then
                            first = pos + fw
                        end
                        local trail = dw(t:gsub("%s+$", ""))
                        if pos + trail > last then
                            last = pos + trail
                        end
                    end
                    pos = pos + dw(t)
                end
            end
            if first then
                sum = sum + (first + last) / 2
                n = n + 1
            end
        end
    end
    ART_CENTER = n > 0 and (sum / n) or 0
    return ART_CENTER
end

local TABS = { "Start", "Sessions", "Terminals" }

local TABS = { "Start", "Sessions", "Terminals" }

-- Full redo composition, built from live captures of the references:
--  * inkcell-settings: accent title + right status, dim notice line,
--    GameTabs with block underline, rail-selected rows, inspector
--    (label / keypath / preview / desc / pinned status), accent footer.
--  * cortex-mk3 hub: topbar mode right, chips row, metric cards
--    (accent title over dim sub), status line, centered nav pill.
--  * cortex agent shell: accent-barred status stack bottom-left.
-- Layout is budgeted: every block is sized against the window and
-- the total is clamped to win_h at construction (footer always fits).
local function render()
    if not st or not vim.api.nvim_buf_is_valid(st.buf) then
        return
    end
    local cols = vim.o.columns
    local win_h = vim.api.nvim_win_get_height(0)
    local margin = 2
    local content_w = math.max(20, cols - margin * 2)
    local wide = cols >= 112
    local menu_w = wide and 46 or math.min(52, content_w)
    local insp_w = wide and (content_w - menu_w - 3) or 0
    st.tab = st.tab or 1
    st.menu_scroll = st.menu_scroll or 1
    local nterm = #st.snap.terminals
    local clock = os.date("%H:%M")

    local lines = {}
    local hl = {}
    local function add(s)
        lines[#lines + 1] = s
        return #lines
    end
    local function span(row, c0, c1, group)
        hl[#hl + 1] = { row, c0, c1, group }
    end
    local mp = string.rep(" ", margin)

    -- Topbar (cortex): accent title left, mode string right.
    local title_txt = "NEOVIM · Home"
    local mode_txt = "mlamkadm-dashboard · nvim " .. vim.version().major .. "." .. vim.version().minor
    if cols < 90 then
        mode_txt = "mlamkadm-dashboard"
    end
    local h1text = mp .. "▌ " .. title_txt
    local gap_w = math.max(1, cols - dw(h1text) - dw(mode_txt) - margin)
    local h1 = add(h1text .. string.rep(" ", gap_w) .. mode_txt)
    span(h1, margin, margin + 1, "DashAccent")
    span(h1, margin + 2, margin + 2 + dw(title_txt), "DashTitle")
    span(h1, dw(lines[h1]) - dw(mode_txt), dw(lines[h1]), "DashDim")

    -- Notice line (settings page dim subtitle).
    local proj = trunc_to(vim.fn.fnamemodify(vim.fn.getcwd(), ":~"), 44)
    local notice = "bespoke config · " .. proj
    if st.snap.branch ~= "" then
        notice = notice .. " · " .. st.snap.branch
    end
    local h2 = add(mp .. "  " .. notice)
    span(h2, 0, dw(lines[h2]), "DashDim")

    -- Chips row (cortex: "session none · registry 97 · ○ idle").
    local chip = mp
        .. "  session "
        .. trunc_to(vim.fn.fnamemodify(vim.fn.getcwd(), ":t"), 18)
        .. "   terminals "
        .. nterm
        .. "   ● live"
    local crow = add(chip)
    span(crow, 0, dw(lines[crow]), "DashDim")
    local dotpos = lines[crow]:find("●", 1, true)
    if dotpos then
        span(crow, dw(lines[crow]:sub(1, dotpos - 1)), dw(lines[crow]:sub(1, dotpos - 1)) + 1, "DashOk")
    end
    add("")

    -- GameTabs row + block underline (hidden on tiny screens).
    st._tab_spans = nil
    st._tab_row = nil
    if cols >= 50 then
        local tab_row = add(mp)
        local tab_spans = {}
        local tx = margin
        for i, tname in ipairs(TABS) do
            local label = " " .. tname .. " "
            local lw = dw(label)
            lines[tab_row] = lines[tab_row] .. label .. " "
            span(tab_row, tx, tx + lw, i == st.tab and "DashTitle" or "DashDim")
            table.insert(tab_spans, { c0 = tx, c1 = tx + lw, idx = i })
            tx = tx + lw + 1
        end
        st._tab_spans = tab_spans
        st._tab_row = tab_row
        local urow = add(mp .. string.rep(" ", tx - margin - 1))
        for _, sp in ipairs(tab_spans) do
            if sp.idx == st.tab then
                span(urow, sp.c0, sp.c1, "DashAccent")
                lines[urow] = lines[urow]:sub(1, sp.c0)
                    .. string.rep("▀", sp.c1 - sp.c0)
                    .. lines[urow]:sub(sp.c0 + 1 + (sp.c1 - sp.c0))
            end
        end
        add("")
    end

    -- Hero art: source-truecolor merged rows, ink-centred.
    local art_h = 13
    if win_h < 30 then
        art_h = 0
    elseif win_h < 38 then
        art_h = 6
    elseif win_h < 48 then
        art_h = 9
    end
    st._art_h = art_h
    if art_h > 0 and ART then
        local frame = ART.frames[st.frame]
        local disp_rows = art_display_rows(frame, art_h)
        st.art_top = #lines + 1
        local center = art_center()
        st.art_pad = math.max(0, math.floor(cols / 2 - center))
        for _, segs in ipairs(disp_rows) do
            local text = art_line_text(segs)
            if text ~= "" then
                local row = add(string.rep(" ", st.art_pad) .. text)
                span(row, math.max(0, st.art_pad - 2), st.art_pad + 62, "DashPanel")
                local c = st.art_pad
                for _, sg in ipairs(segs) do
                    local w = dw(sg[2])
                    if w > 0 then
                        span(row, c, c + w, src_hl(sg[1]))
                    end
                    c = c + w
                end
            else
                add("")
            end
        end
        add("")
    end

    -- Metric cards (cortex OPEN/NEW/SESS/REG): accent title, dim sub.
    st._card_spans = nil
    st._card_first = nil
    if cols >= 70 and win_h >= 34 then
        local cards = {
            { title = "FIND", sub = "find_files" },
            { title = "RECENT", sub = "oldfiles" },
            { title = "TERMINALS", sub = nterm .. " running" },
            { title = "SETTINGS", sub = "preferences" },
        }
        local gap = 3
        local card_w = math.max(14, math.floor((content_w - gap * (#cards - 1)) / #cards))
        local card_first = #lines + 1
        st._card_spans = {}
        local cx = margin
        for ci = 1, #cards do
            table.insert(st._card_spans, { c0 = cx, c1 = cx + card_w, idx = ci })
            cx = cx + card_w + gap
        end
        st._card_first = card_first
        local row1 = mp
        local row2 = mp
        for ci, card in ipairs(cards) do
            local x0 = st._card_spans[ci].c0
            row1 = pad_to(row1, x0) .. "▌ " .. trunc_to(card.title, card_w - 2)
            row2 = pad_to(row2, x0) .. "  " .. trunc_to(card.sub, card_w - 2)
            span(card_first, x0, x0 + card_w, "DashPanel")
            span(card_first + 1, x0, x0 + card_w, "DashPanel")
            span(card_first, x0, x0 + 1, "DashAccent")
            span(card_first, x0 + 1, x0 + card_w, "DashTitle")
            span(card_first + 1, x0, x0 + card_w, "DashDim")
        end
        add(row1)
        add(row2)
        add("")
    end

    -- Inspector content per tab (settings-page sections).
    local insp = {}
    local function iadd(s)
        insp[#insp + 1] = s
    end
    if st.tab == 2 then
        iadd("SESSIONS")
        iadd("auto-session · stdpath data")
        if #st.snap.sessions == 0 then
            iadd("  (none saved)")
        else
            for _, sname in ipairs(st.snap.sessions) do
                iadd("  " .. sname)
            end
        end
        iadd("")
        iadd("open via <leader>sl")
    elseif st.tab == 3 then
        iadd("TERMINALS")
        iadd("termd · this project")
        if #st.snap.terminals == 0 then
            iadd("  (none this project)")
        else
            for _, t in ipairs(st.snap.terminals) do
                local run = t.running ~= "" and t.running or "shell"
                iadd("  " .. t.key .. " · " .. run .. " · " .. t.size)
            end
        end
        iadd("")
        iadd("click a row to jump")
    else
        iadd("SESSION")
        iadd("cwd · branch · dirty")
        iadd("cwd       " .. trunc_to(st.snap.cwd, insp_w ~= 0 and (insp_w - 10) or 40))
        iadd("branch    " .. (st.snap.branch ~= "" and st.snap.branch or "—"))
        iadd(
            "dirty     "
                .. (st.snap.dirty ~= nil and st.snap.dirty >= 0 and tostring(st.snap.dirty) .. " files" or "—")
        )
        iadd("terminals")
        if #st.snap.terminals == 0 then
            iadd("  (none this project)")
        else
            for _, t in ipairs(st.snap.terminals) do
                local run = t.running ~= "" and t.running or "shell"
                iadd("  " .. t.key .. " · " .. run .. " · " .. t.size)
            end
        end
        iadd("")
        iadd("SYSTEM")
        iadd("editor  nvim " .. vim.version().major .. "." .. vim.version().minor .. "." .. vim.version().patch)
        iadd(
            "git     "
                .. (
                    st.snap.dirty ~= nil
                        and st.snap.dirty >= 0
                        and (st.snap.dirty == 0 and "clean" or (st.snap.dirty .. " dirty files"))
                    or "—"
                )
        )
        iadd("termd   " .. nterm .. " sessions in this project")
        iadd("loadavg " .. (st.snap.loadavg or "—"))
        iadd("")
        iadd("RECENT")
        if #st.snap.recent == 0 then
            iadd("  (none)")
        else
            for _, f in ipairs(st.snap.recent) do
                iadd("  " .. f)
            end
        end
    end
    -- Pinned inspector status (settings page pins default/status low).
    local pin = { "termd   " .. nterm .. " sessions", clock .. " · ml.amkadm" }

    -- Body budget: everything above + body + 3 footer rows == win_h.
    local menu_first = #lines + 1
    local footer_rows = 3
    local body_h = math.max(1, win_h - #lines - footer_rows)
    -- Pin inspector status to the bottom of the body.
    local insp_body = {}
    local pin_at = body_h - #pin + 1
    for i = 1, body_h do
        if i >= pin_at then
            insp_body[i] = pin[i - pin_at + 1]
        else
            insp_body[i] = insp[i] or ""
        end
    end
    if st.sel < st.menu_scroll then
        st.menu_scroll = st.sel
    elseif st.sel > st.menu_scroll + body_h - 1 then
        st.menu_scroll = st.sel - body_h + 1
    end
    st.menu_scroll = math.max(1, math.min(st.menu_scroll, math.max(1, #ITEMS - body_h + 1)))
    for bi = 1, body_h do
        local row = #lines + 1
        local idx = st.menu_scroll + bi - 1
        local item = ITEMS[idx]
        local left = ""
        if item then
            local sel = idx == st.sel
            local accent = sel and "▌" or " "
            local icon = " " .. item.icon .. " "
            local key_txt = "[" .. item.key .. "]"
            local label_w = menu_w - 2 - dw(icon) - dw(key_txt) - 2
            left = string.format("%s%s%s %s", accent, icon, pad_to(item.label, math.max(8, label_w)), key_txt)
            left = trunc_to(left, menu_w)
            span(row, margin, margin + menu_w, sel and "DashSel" or "DashPanel")
            if sel then
                span(row, margin, margin + 1, "DashAccent")
            end
            span(row, margin + dw(left) - dw(key_txt), margin + dw(left), "DashKey")
        else
            span(row, margin, margin + menu_w, "DashPanel")
        end
        local line = mp .. pad_to(left, menu_w)
        if wide then
            local insp_line = trunc_to(insp_body[bi] or "", insp_w)
            local pinned = bi >= pin_at
            if insp_line ~= "" then
                span(
                    row,
                    margin + menu_w + 3,
                    margin + menu_w + 3 + dw(insp_line),
                    (bi == 1 and not pinned) and "DashTitle" or "DashDim"
                )
            end
            line = line .. " │ " .. insp_line
        end
        add(line)
    end
    st.menu_first = menu_first
    st._menu_w = menu_w
    st._insp_term_first = (wide and st.tab == 3) and (menu_first + 2) or nil

    if not wide then
        -- No room for the side panel: session summary rides the notice
        -- line only (already in header); body stays menu-only.
    end

    -- Footer: cortex status line, settings hints, centered nav pill.
    local status_txt = mp .. "  " .. trunc_to(proj, math.max(10, cols - 30)) .. " · " .. nterm .. " terminals"
    local srow = add(status_txt)
    span(srow, 0, dw(lines[srow]), "DashDim")
    local hints = "j/k move · Enter run · Tab switch · wheel/click · q quit"
    local hrow = add(mp .. "▌  " .. trunc_to(hints, math.max(10, cols - 8)))
    span(hrow, 0, dw(lines[hrow]), "DashDim")
    span(hrow, margin, margin + 1, "DashAccent")
    local pill_parts = {
        { k = "f", label = "Find" },
        { k = "r", label = "Recent" },
        { k = "g", label = "Grep" },
        { k = "s", label = "Sessions" },
        { k = "t", label = "TUI" },
        { k = "k", label = "Keys" },
        { k = ",", label = "Settings" },
        { k = "q", label = "Quit" },
    }
    local pill_text = ""
    for i, p in ipairs(pill_parts) do
        if i > 1 then
            pill_text = pill_text .. "   "
        end
        pill_text = pill_text .. p.k .. " " .. p.label
    end
    local pill_w = dw(pill_text)
    local pill_x = math.max(0, math.floor((cols - pill_w) / 2))
    local prow = add(string.rep(" ", pill_x) .. pill_text)
    st._pill_row = prow
    st._pill_spans = {}
    local px = pill_x
    for i, p in ipairs(pill_parts) do
        if i > 1 then
            px = px + 3
        end
        span(prow, px, px + 1, "DashAccent")
        span(prow, px + 1, px + 1 + dw(p.k) + 1 + dw(p.label), "DashDim")
        table.insert(st._pill_spans, { c0 = px, c1 = px + 1 + dw(p.k) + 1 + dw(p.label), key = p.k })
        px = px + 1 + dw(p.k) + 1 + dw(p.label)
    end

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
    if vim.api.nvim_get_current_buf() == st.buf then
        pcall(vim.api.nvim_win_set_cursor, 0, { math.min(menu_first + st.sel - st.menu_scroll, #lines), 0 })
    end
end

local function redraw_art()
    if not st or not ART then
        return
    end
    if vim.api.nvim_get_current_buf() ~= st.buf or not vim.api.nvim_buf_is_valid(st.buf) then
        return
    end
    if not st._art_h or st._art_h == 0 then
        return
    end
    st.frame = (st.frame % #ART.frames) + 1
    local frame = ART.frames[st.frame]
    local top = st.art_top
    local rows = art_display_rows(frame, st._art_h)
    if not top or top + #rows - 1 > vim.api.nvim_buf_line_count(st.buf) then
        return
    end
    local padstr = string.rep(" ", st.art_pad or 0)
    local padded = {}
    for _, segs in ipairs(rows) do
        padded[#padded + 1] = padstr .. art_line_text(segs)
    end
    vim.bo[st.buf].modifiable = true
    pcall(vim.api.nvim_buf_set_lines, st.buf, top - 1, top - 1 + #padded, false, padded)
    vim.bo[st.buf].modifiable = false
    -- set_lines destroys extmarks on replaced lines: re-apply backdrop
    -- + per-segment source truecolors every frame.
    pcall(vim.api.nvim_buf_clear_namespace, st.buf, st.ns, top - 1, top - 1 + #padded)
    local pad = st.art_pad or 0
    for idx, segs in ipairs(rows) do
        local row0 = top + idx - 2
        local l = padded[idx]
        pcall(vim.api.nvim_buf_set_extmark, st.buf, st.ns, row0, math.max(0, pad - 2), {
            end_col = math.min(#l, pad + 62),
            hl_group = "DashPanel",
            priority = 5,
        })
        local c = pad
        for _, sg in ipairs(segs) do
            local w = #sg[2]
            if w > 0 then
                pcall(vim.api.nvim_buf_set_extmark, st.buf, st.ns, row0, c, {
                    end_col = c + w,
                    hl_group = src_hl(sg[1]),
                    priority = 10,
                })
            end
            c = c + w
        end
    end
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
    -- (window targeting happens below, before first render)
    -- Target the main (non-float) window: if the user already pulled up
    -- a terminal float during startup, dashboard must not replace its
    -- buffer (that is how a running session got visually buried).
    local target_win = 0
    local cur_cfg = vim.api.nvim_win_get_config(0)
    if cur_cfg.relative ~= "" then
        for _, w in ipairs(vim.api.nvim_list_wins()) do
            if vim.api.nvim_win_get_config(w).relative == "" then
                target_win = w
                break
            end
        end
    end
    if target_win ~= 0 then
        vim.api.nvim_set_current_win(target_win)
    end

    st = {
        buf = buf,
        sel = 1,
        menu_scroll = 1,
        frame = 1,
        tick = 0,
        ns = vim.api.nvim_create_namespace("mlamkadm_dashboard"),
        snap = empty_snap(),
        branch_at = vim.uv.now(),
    }
    if target_win ~= 0 then
        vim.api.nvim_win_set_buf(target_win, buf)
    else
        vim.cmd("enew")
        vim.api.nvim_win_set_buf(0, buf)
    end
    vim.wo[0].number = false
    vim.wo[0].relativenumber = false
    vim.wo[0].signcolumn = "no"
    vim.wo[0].wrap = false
    vim.wo[0].list = false
    vim.wo[0].cursorline = false

    render()
    refresh_async(st.snap, function()
        if st then
            render()
        end
    end)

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
    local function cycle_tab(dir)
        st.tab = ((st.tab - 1 + dir) % #TABS) + 1
        render()
    end
    map("<Tab>", function()
        cycle_tab(1)
    end)
    map("<S-Tab>", function()
        cycle_tab(-1)
    end)
    map("<MouseLeft>", function()
        local m = vim.fn.getmousepos()
        if m.winid ~= vim.api.nvim_get_current_win() then
            return
        end
        if st._tab_row and m.row == st._tab_row and st._tab_spans and m.column > 0 then
            for _, sp in ipairs(st._tab_spans) do
                if m.column - 1 >= sp.c0 and m.column - 1 < sp.c1 then
                    st.tab = sp.idx
                    render(st)
                    return
                end
            end
        end
        if st._card_first and m.row >= st._card_first and m.row <= st._card_first + 1 and st._card_spans then
            for _, sp in ipairs(st._card_spans) do
                if m.column - 1 >= sp.c0 and m.column - 1 < sp.c1 then
                    local ckeys = { "f", "r", nil, "," }
                    local ckey = ckeys[sp.idx]
                    if sp.idx == 3 then
                        st.tab = 3
                        render(st)
                    elseif ckey then
                        for i, it in ipairs(ITEMS) do
                            if it.key == ckey then
                                st.sel = i
                            end
                        end
                        activate()
                    end
                    return
                end
            end
        end
        if st._pill_row and m.row == st._pill_row and st._pill_spans then
            for _, sp in ipairs(st._pill_spans) do
                if m.column - 1 >= sp.c0 and m.column - 1 < sp.c1 then
                    for i, it in ipairs(ITEMS) do
                        if it.key == sp.key then
                            st.sel = i
                        end
                    end
                    activate()
                    return
                end
            end
        end
        if st._insp_term_first and m.row >= st._insp_term_first and m.column > (st._menu_w or 0) + 6 then
            local t = st.snap.terminals[m.row - st._insp_term_first + 1]
            if t then
                local T = require("mlamkadm.core.terminal")
                for _, lt in ipairs(T.list_terminals()) do
                    if lt.key == t.key then
                        T.toggle(lt.id)
                        break
                    end
                end
            end
            return
        end
        local idx = (st.menu_scroll or 1) + m.row - (st.menu_first or 0) - 1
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
                    -- Async refresh: never fork+wait on the timer path.
                    local okD, D = pcall(require, "mlamkadm.core.termd")
                    if okD then
                        D.live_sessions_async(function(map)
                            if map and st then
                                st.snap.terminals = terminals_from(map, st.snap.cwd)
                                if vim.uv.now() - (st.branch_at or 0) > 30000 then
                                    st.branch_at = vim.uv.now()
                                    refresh_async(st.snap, function()
                                        if st then
                                            render()
                                        end
                                    end)
                                end
                                render()
                            end
                        end)
                    end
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
    -- Parse the 568K art data well after startup (keeps launch at
    -- ~190ms and keeps M.open synchronous so auto-session restore
    -- cannot land mid-open). Dashboard renders without art until
    -- this fires, then re-renders with it.
    vim.defer_fn(function()
        if not ART then
            local ok, art = pcall(require, "mlamkadm.core.dashboard_art")
            if ok then
                ART = art
            end
        end
        if st then
            render()
        end
    end, 600)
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
                    -- Only if still on the empty startup buffer in a
                    -- non-float window (user may have pulled a terminal
                    -- up during the startup window; never hijack it).
                    local cfg = vim.api.nvim_win_get_config(0)
                    if vim.api.nvim_get_current_buf() == buf and cfg.relative == "" then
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
