-- /lua/mlamkadm/core/title.lua
-- Window title reflects the auto-session project (CWD) name. For a managed
-- terminal buffer we also show the terminal identity (workspace · key) so a
-- float is identifiable from the terminal emulator's title bar.

local M = {}

local function project_name()
    local cwd = vim.fn.getcwd()
    local name = vim.fn.fnamemodify(cwd, ":t")
    if name == "" then
        name = "home"
    end
    return name
end

local function terminal_identity(buf)
    if vim.bo[buf].buftype ~= "terminal" then
        return nil, nil
    end
    return vim.b[buf].mlamkadm_term_key, vim.b[buf].mlamkadm_term_ws
end

local function refresh_title()
    local buf = vim.api.nvim_get_current_buf()
    local key, ws = terminal_identity(buf)
    if key then
        local label = project_name() .. " · "
        if ws and ws ~= "" then
            label = label .. ws .. " · "
        end
        vim.o.titlestring = label .. key
    else
        vim.o.titlestring = project_name() .. " · %t%m"
    end
end

function M.setup()
    vim.o.title = true
    vim.o.titleold = "" -- don't leave a stale terminal title on exit

    refresh_title()
    local group = vim.api.nvim_create_augroup("MlamkadmTitle", { clear = true })
    vim.api.nvim_create_autocmd({ "BufEnter", "DirChanged" }, {
        group = group,
        callback = refresh_title,
        desc = "Refresh window title (terminal-aware)",
    })
end

return M
