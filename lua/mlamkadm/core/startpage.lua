-- Inkcell startpage: native TUI (examples/startpage in ~/repos/active/inkcell)
-- launched in a fullscreen termd terminal on empty startup and via
-- :Startpage / <leader>os. Actions inside the app call back into this
-- nvim over $NVIM. Lifecycle rides the terminal registry: launched via
-- exec, the daemon session ends when the app exits and on_term_exit
-- closes the float, revealing whatever was behind it (alpha).
local M = {}

local BIN = vim.fn.expand("~/.local/bin/startpage")
local CMD = "exec " .. BIN

function M.open()
    -- Purge a dead startpage term (app exited but registry lingers):
    -- toggle() would otherwise resurrect its exited buffer.
    local T = require("mlamkadm.core.terminal")
    for _, t in ipairs(T.list_terminals()) do
        if t.key == "startpage" and not t.alive then
            T.kill_term(t.id)
        end
    end
    if vim.fn.executable(BIN) == 0 then
        vim.notify("startpage: binary not found at " .. BIN, vim.log.levels.WARN)
        return
    end
    require("mlamkadm.core.terminal").toggle(CMD, {
        key = "startpage",
        title = "Startpage",
        width = 1,
        height = 1,
        position = "center",
    })
end

function M.setup()
    vim.api.nvim_create_user_command("Startpage", M.open, { desc = "Open inkcell startpage" })
    -- The app exiting must close its float+buffer outright (the generic
    -- on_term_exit path races daemon reap state and can leave the
    -- exited frame on screen).
    vim.api.nvim_create_autocmd("TermClose", {
        group = vim.api.nvim_create_augroup("StartpageTermClose", { clear = true }),
        callback = function(args)
            if vim.b[args.buf].mlamkadm_term_key ~= "startpage" then
                return
            end
            vim.schedule(function()
                local T = require("mlamkadm.core.terminal")
                for _, t in ipairs(T.list_terminals()) do
                    if t.key == "startpage" then
                        T.kill_term(t.id)
                    end
                end
            end)
        end,
        desc = "startpage: close float when the app exits",
    })
    vim.api.nvim_create_autocmd("VimEnter", {
        group = vim.api.nvim_create_augroup("StartpageAutoOpen", { clear = true }),
        once = true,
        callback = function()
            if vim.fn.argc() > 0 then
                return
            end
            local buf = vim.api.nvim_get_current_buf()
            if vim.api.nvim_buf_get_name(buf) ~= "" then
                return
            end
            local lines = vim.api.nvim_buf_get_lines(buf, 0, 1, false)
            if #lines > 1 or (lines[1] or "") ~= "" then
                return
            end
            vim.defer_fn(function()
                -- Still on the empty startup buffer in a non-float window?
                -- (User may have pulled a terminal up meanwhile; never
                -- hijack a focused float.)
                local cfg = vim.api.nvim_win_get_config(0)
                if vim.api.nvim_get_current_buf() == buf and cfg.relative == "" then
                    M.open()
                end
            end, 50)
        end,
        desc = "startpage: auto-open on empty startup",
    })
end

return M
