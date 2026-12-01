-- lua/mlamkadm/utils/lsp_idle.lua
-- LSP idle policy: release resident project-index memory for the heavy
-- language servers (clangd, pyright, jdtls, rust-analyzer) after a period of
-- inactivity, and transparently re-attach when the user returns.
--
-- Correctness rules (learned the hard way):
--   * Never stop a client without a root_dir: one-off/single-file clients
--     cannot be restarted deterministically.
--   * Remember the EXACT client config (client.config) before stopping and
--     restart it with vim.lsp.start() — re-firing FileType re-runs every
--     FileType autocmd in the editor and is not a reliable restart.
--   * Only stop once per idle period (flag reset by activity), and only
--     clients whose buffers are not currently focused.

local M = {}

-- The resident-index hogs, keyed by client.name.
local HEAVY = {
    clangd = true,
    pyright = true,
    jdtls = true,
    rust_analyzer = true,
}

local FT_TO_SERVER = {
    c = "clangd",
    cpp = "clangd",
    cuda = "clangd",
    objc = "clangd",
    objcpp = "clangd",
    python = "pyright",
    java = "jdtls",
    rust = "rust_analyzer",
}

local idle_timeout_ms = (20 * 60) * 1000
local check_interval_ms = 30 * 1000

local last_activity_ms = (vim.uv or vim.loop).now()
local check_timer = nil
local idle_done = false

-- root -> list of remembered client configs we stopped because of idleness.
local stopped = {}

local function now_ms()
    return (vim.uv or vim.loop).now()
end

local function mark_activity()
    last_activity_ms = now_ms()
    idle_done = false
end

local function client_root(client)
    -- nvim 0.12: client.root_dir is a METHOD, not a string. Prefer the
    -- workspace folder URI; fall back to a string config root.
    local wf = client.workspace_folders and client.workspace_folders[1]
    if wf and wf.uri then
        return vim.uri_to_fname(wf.uri)
    end
    local cfg_root = client.config and client.config.root_dir
    if type(cfg_root) == "string" then
        return cfg_root
    end
    return nil
end

--- True when any buffer of this client is currently focused.
local function is_focused(client)
    local cur = vim.api.nvim_get_current_buf()
    for buf in pairs(client.attached_buffers or {}) do
        if buf == cur then
            return true
        end
    end
    return false
end

--- Stop governed heavy clients that have a root. Returns true if any stopped.
local function stop_idle_clients(force)
    local did = false
    for _, client in ipairs(vim.lsp.get_clients()) do
        local name = client.name or ""
        if HEAVY[name] and (force or not is_focused(client)) then
            local root = client_root(client)
            if root and root ~= "" then
                local config = vim.deepcopy(client.config or {})
                config.name = name
                config.cmd = config.cmd or client.config.cmd
                stopped[root] = stopped[root] or {}
                table.insert(stopped[root], config)
                pcall(function()
                    client:stop(false)
                end)
                did = true
            end
        end
    end
    return did
end

--- Re-attach the heavy server(s) for a buffer if we stopped its root.
local function maybe_resume(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_is_valid(bufnr) then
        return
    end
    if vim.bo[bufnr].buftype ~= "" then
        return
    end

    local file = vim.api.nvim_buf_get_name(bufnr)
    if file == "" then
        return
    end

    local server = FT_TO_SERVER[vim.bo[bufnr].filetype]
    if not server then
        return
    end

    local matching_root = nil
    for root in pairs(stopped) do
        if file == root or vim.startswith(file, root .. "/") then
            matching_root = root
            break
        end
    end
    if not matching_root then
        return
    end

    local alive = false
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr })) do
        if client.name == server then
            alive = true
            break
        end
    end
    if not alive then
        for _, config in ipairs(stopped[matching_root]) do
            if config.name == server then
                local ok, err = pcall(vim.lsp.start, config, { bufnr = bufnr })
                if not ok then
                    vim.notify("lsp_idle: failed to resume " .. server .. ": " .. tostring(err), vim.log.levels.WARN)
                end
            end
        end
    end
    stopped[matching_root] = nil
end

local function check_and_act()
    if idle_done then
        return
    end
    if now_ms() - last_activity_ms < idle_timeout_ms then
        return
    end
    if stop_idle_clients() then
        idle_done = true
    end
end

local group = nil

--- @param opts? {idle_min?: integer, check_sec?: integer}
function M.setup(opts)
    opts = opts or {}
    idle_timeout_ms = (opts.idle_min or 20) * 60 * 1000
    check_interval_ms = (opts.check_sec or 30) * 1000

    if group then
        vim.api.nvim_del_augroup_by_id(group)
    end
    group = vim.api.nvim_create_augroup("HeavyLspIdlePolicy", { clear = true })

    vim.api.nvim_create_autocmd(
        { "CursorMoved", "CursorMovedI", "InsertEnter", "TextChanged", "TextChangedI", "BufEnter", "WinEnter" },
        { group = group, callback = mark_activity, desc = "lsp_idle: reset idle clock on activity" }
    )
    vim.api.nvim_create_autocmd({ "BufEnter", "InsertEnter" }, {
        group = group,
        callback = function(ev)
            maybe_resume(ev.buf)
        end,
        desc = "lsp_idle: re-attach heavy server on use",
    })

    if check_timer then
        check_timer:stop()
        check_timer:close()
    end
    check_timer = (vim.uv or vim.loop).new_timer()
    check_timer:start(check_interval_ms, check_interval_ms, vim.schedule_wrap(check_and_act))
end

-- Manual / debug hooks.
M.stop_now = function()
    mark_activity()
    -- Manual stop is explicit: even a focused buffer is released.
    if stop_idle_clients(true) then
        idle_done = true
    end
end
M.resume_now = function(bufnr)
    return maybe_resume(bufnr or vim.api.nvim_get_current_buf())
end
M.set_timeout_min = function(min)
    idle_timeout_ms = min * 60 * 1000
end
M._state = function()
    return { last_activity_ms = last_activity_ms, idle_done = idle_done, stopped = vim.tbl_keys(stopped) }
end

return M
