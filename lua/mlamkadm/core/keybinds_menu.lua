-- Searchable keybind browser: every mapping, described, in Telescope.
--
-- Harvests live mappings from Neovim itself (so plugin maps registered by
-- lazy.nvim stubs are included), normalizes them, and presents one
-- searchable list: mode, lhs, description. <CR> executes the mapping,
-- <C-y> yanks its lhs. Curated entries cover buffer-local terminal maps
-- that nvim_get_keymap (global only) cannot see.
--
--   :Keybinds        or   <leader>fk

local M = {}

local function display_lhs(lhs)
    -- nvim_get_keymap returns the leader as a literal space (" c");
    -- plugin specs may spell it "<Space>c" or "<leader>c".
    if lhs:sub(1, 1) == " " then
        return "<leader>" .. lhs:sub(2)
    elseif lhs:sub(1, 7) == "<Space>" then
        return "<leader>" .. lhs:sub(8)
    end
    return lhs
end

local function is_leader(lhs)
    return lhs:sub(1, 1) == " " or lhs:sub(1, 7) == "<Space>" or lhs:sub(1, 8) == "<leader>"
end

local function fallback_desc(m)
    if m.desc and m.desc ~= "" then
        return m.desc
    end
    if m.rhs and m.rhs ~= "" then
        local rhs = m.rhs:gsub("^<cmd>", ""):gsub("<[Cc][Rr]>$", ""):gsub("<CR>$", "")
        if #rhs > 48 then
            rhs = rhs:sub(1, 48) .. "…"
        end
        return rhs
    end
    if m.callback then
        return "(lua callback)"
    end
    return ""
end

local EXTRAS = {
    {
        mode = "t",
        lhs = "<C-t>",
        desc = "Terminal: hide/show (buffer-local close key)",
        feed = "<C-t>",
    },
    {
        mode = "t",
        lhs = "<C-Esc>",
        desc = "Terminal: exit to normal mode (buffer-local)",
        feed = nil,
    },
    {
        mode = "n",
        lhs = "<leader>th",
        desc = "Terminal: full history buffer",
        feed = nil,
    },
}

local function harvest()
    local seen = {}
    local out = {}
    for _, mode in ipairs({ "n", "v", "x", "i", "t", "c", "o" }) do
        local ok, maps = pcall(vim.api.nvim_get_keymap, mode)
        if ok then
            for _, m in ipairs(maps) do
                local key = mode .. "\0" .. m.lhs
                if not seen[key] then
                    seen[key] = true
                    table.insert(out, {
                        mode = mode,
                        lhs = m.lhs,
                        desc = fallback_desc(m),
                        rhs = m.rhs,
                        callback = m.callback,
                        leader = is_leader(m.lhs),
                    })
                end
            end
        end
    end
    for _, e in ipairs(EXTRAS) do
        local key = e.mode .. "\0" .. e.lhs
        if not seen[key] then
            seen[key] = true
            e.leader = is_leader(e.lhs)
            table.insert(out, e)
        end
    end
    table.sort(out, function(a, b)
        local al, bl = a.leader and 0 or 1, b.leader and 0 or 1
        if al ~= bl then
            return al < bl
        end
        if a.mode ~= b.mode then
            return a.mode < b.mode
        end
        return a.lhs < b.lhs
    end)
    return out
end

local function execute(entry)
    if entry.callback then
        local ok, err = pcall(entry.callback)
        if not ok then
            vim.notify("keybind failed: " .. tostring(err), vim.log.levels.ERROR)
        end
        return
    end
    local keys = entry.rhs or entry.feed
    if keys and keys ~= "" then
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
    end
end

function M.open()
    local ok_t = pcall(require, "telescope")
    if not ok_t then
        vim.notify("telescope not available", vim.log.levels.ERROR)
        return
    end
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local sorters = require("telescope.sorters")
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    local previewers = require("telescope.previewers")
    local conf = require("telescope.config").values

    local entries = harvest()
    local previewer = previewers.new_buffer_previewer({
        title = "Keybind details",
        define_preview = function(self, entry)
            local e = entry.value
            local lines = {
                "mode:        " .. e.mode,
                "lhs:         " .. display_lhs(e.lhs),
                "description: " .. (e.desc ~= "" and e.desc or "(none)"),
                "leader:      " .. tostring(e.leader),
            }
            if e.callback then
                lines[#lines + 1] = "kind:        lua callback"
            elseif e.rhs and e.rhs ~= "" then
                lines[#lines + 1] = "kind:        rhs"
                lines[#lines + 1] = "rhs:         " .. e.rhs
            elseif e.feed then
                lines[#lines + 1] = "kind:        feedkeys (buffer-local)"
            else
                lines[#lines + 1] = "kind:        display only"
            end
            lines[#lines + 1] = ""
            lines[#lines + 1] = "<CR> execute · <C-y> yank lhs"
            pcall(vim.api.nvim_buf_set_lines, self.state.bufnr, 0, -1, false, lines)
        end,
    })

    pickers
        .new({}, {
            prompt_title = "Keybinds — search everything",
            finder = finders.new_table({
                results = entries,
                entry_maker = function(e)
                    local lhs = display_lhs(e.lhs)
                    return {
                        value = e,
                        display = string.format("[%s] %-24s %s", e.mode, lhs, e.desc),
                        ordinal = e.mode .. " " .. lhs .. " " .. e.desc .. " " .. (e.rhs or ""),
                    }
                end,
            }),
            sorter = sorters.get_fuzzy_file(),
            previewer = previewer,
            attach_mappings = function(prompt_bufnr, map)
                actions.select_default:replace(function()
                    local sel = action_state.get_selected_entry()
                    actions.close(prompt_bufnr)
                    if sel then
                        vim.schedule(function()
                            execute(sel.value)
                        end)
                    end
                end)
                local yank = function()
                    local sel = action_state.get_selected_entry()
                    if sel then
                        local lhs = display_lhs(sel.value.lhs)
                        vim.fn.setreg("+", lhs)
                        vim.fn.setreg('"', lhs)
                        vim.notify("Yanked: " .. lhs, vim.log.levels.INFO, { title = "Keybinds" })
                    end
                end
                map({ "i", "n" }, "<C-y>", yank)
                return true
            end,
        })
        :find()
end

function M.setup()
    vim.api.nvim_create_user_command("Keybinds", function()
        M.open()
    end, { desc = "Search all keybindings (Telescope)" })
    vim.keymap.set("n", "<leader>fk", function()
        M.open()
    end, { desc = "Keybinds (search all)" })
end

return M
